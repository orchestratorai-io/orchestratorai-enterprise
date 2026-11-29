import { Injectable, UnauthorizedException } from '@nestjs/common';
import { IdentityProvider } from '../interfaces/identity-provider.interface';
import { AuthenticatedPrincipal } from '../interfaces/authenticated-principal.interface';
import { verifyOidcTokenFromEnv } from './oidc-jwt-verifier.util';

@Injectable()
export class GoogleOidcIdentityProvider implements IdentityProvider {
  async validateToken(token: string): Promise<AuthenticatedPrincipal> {
    const claims = await verifyOidcTokenFromEnv(token, {
      providerLabel: 'Google OIDC',
      issuerUrl: 'GOOGLE_ISSUER_URL',
      audience: 'GOOGLE_CLIENT_ID',
      jwksUri: 'GOOGLE_JWKS_URI',
    });

    const subject = claims.sub;
    if (!subject) {
      throw new UnauthorizedException(
        'Google OIDC token missing subject claim',
      );
    }
    if (typeof claims.iss !== 'string' || claims.iss.trim() === '') {
      throw new UnauthorizedException('Google OIDC token missing issuer claim');
    }
    const email = claims.email;
    // A third-party address can outlive Google's original verification.
    const isAuthoritativeEmail =
      typeof email === 'string' && claims.email_verified === true &&
      (email.toLowerCase().endsWith('@gmail.com') ||
        (typeof claims.hd === 'string' && claims.hd.trim().length > 0));

    return {
      id: subject,
      issuer: claims.iss,
      subject,
      email: isAuthoritativeEmail ? email : undefined,
      aud: Array.isArray(claims.aud) ? claims.aud.join(',') : claims.aud,
      role: typeof claims.role === 'string' ? claims.role : undefined,
      appMetadata: {},
      userMetadata: {},
      identities: [],
      rawClaims: claims as Record<string, unknown>,
    };
  }
}
