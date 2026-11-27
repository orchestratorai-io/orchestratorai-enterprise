/// <reference types="vitest/jsdom" />
import { vi } from 'vitest';

// Use this test environment's storage even when Node defines Web Storage globals.
vi.stubGlobal('localStorage', jsdom.window.localStorage);
vi.stubGlobal('sessionStorage', jsdom.window.sessionStorage);
