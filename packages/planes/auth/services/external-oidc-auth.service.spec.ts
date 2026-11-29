import { Test } from '@nestjs/testing';
import { DATABASE_SERVICE } from '@/database';
import { InternalIdentityLinkService } from '../client/services/internal-identity-link.service';
import { IDENTITY_PROVIDER } from '../interfaces/identity-provider.interface';
import { ExternalOidcAuthService, OIDC_LEGACY_IMPLICIT_ACCESS } from './external-oidc-auth.service';

const principal = {
  id: 'fixture-subject',
  issuer: 'https://oidc.example.invalid',
  subject: 'fixture-subject',
  email: 'user@example.invalid',
  rawClaims: {},
};

async function setup(legacyImplicitAccess = false) {
  const lookup = jest.fn().mockResolvedValue({ data: null, error: null });
  const profile = jest.fn().mockResolvedValue({
    data: { display_name: 'Fixture', organization_slug: 'engineering' },
    error: null,
  });
  const insert = jest.fn().mockResolvedValue({ error: null });
  const rpc = jest.fn().mockResolvedValue({ data: [], error: null });
  const eq = jest.fn().mockReturnValue({ maybeSingle: lookup, single: profile });
  const from = jest.fn().mockReturnValue({ select: jest.fn().mockReturnValue({ eq }), insert });
  const findInternalUserId = jest.fn().mockResolvedValue(null);
  const upsertIdentityLink = jest.fn().mockResolvedValue(undefined);
  const module = await Test.createTestingModule({
    providers: [
      ExternalOidcAuthService,
      { provide: OIDC_LEGACY_IMPLICIT_ACCESS, useValue: legacyImplicitAccess },
      { provide: DATABASE_SERVICE, useValue: { from, rpc } },
      { provide: IDENTITY_PROVIDER, useValue: {} },
      { provide: InternalIdentityLinkService, useValue: { findInternalUserId, upsertIdentityLink } },
    ],
  }).compile();
  return { service: module.get(ExternalOidcAuthService), lookup, insert, rpc, from, upsertIdentityLink };
}

it('provisions a Google identity without assigning a default organization or role', async () => {
  const { service, from, insert, upsertIdentityLink } = await setup();

  const userId = await service.resolveInternalUserId(principal);

  expect(insert).toHaveBeenCalledWith(expect.objectContaining({
    id: userId, email: principal.email, organization_slug: null,
  }));
  expect(upsertIdentityLink).toHaveBeenCalledWith(userId, principal);
  expect(from.mock.calls).toEqual([['authz', 'users'], ['authz', 'users']]);
});

it('links a pre-provisioned Google user without changing role assignments', async () => {
  const { service, lookup, insert, upsertIdentityLink } = await setup();
  lookup.mockResolvedValueOnce({ data: { id: 'existing-user' }, error: null });

  await expect(service.resolveInternalUserId(principal)).resolves.toBe('existing-user');
  expect(upsertIdentityLink).toHaveBeenCalledWith('existing-user', principal);
  expect(insert).not.toHaveBeenCalled();
});

it('reports only explicit Google RBAC access, including a later tenant grant', async () => {
  const { service, lookup, rpc } = await setup();
  lookup.mockResolvedValue({ data: { id: 'existing-user' }, error: null });
  const user = { ...principal, id: 'existing-user' };

  await expect(service.getCurrentUser(user, 'fixture')).resolves.toMatchObject({
    roles: [], organizationAccess: [],
  });
  rpc.mockResolvedValueOnce({ data: [{ role_name: 'member', organization_slug: 'engineering' }], error: null });
  await expect(service.getCurrentUser(user, 'fixture')).resolves.toMatchObject({
    roles: ['member'], organizationAccess: ['engineering'],
  });
});

it('keeps the existing first-login role for Azure OIDC', async () => {
  const { service, lookup, insert, from } = await setup(true);
  lookup.mockResolvedValueOnce({ data: null, error: null });
  lookup.mockResolvedValueOnce({ data: { id: 'configured-role' }, error: null });

  const userId = await service.resolveInternalUserId(principal);

  expect(from).toHaveBeenCalledWith('authz', 'rbac_user_org_roles');
  expect(insert).toHaveBeenLastCalledWith({
    user_id: userId, organization_slug: '*', role_id: 'configured-role',
  });
});
