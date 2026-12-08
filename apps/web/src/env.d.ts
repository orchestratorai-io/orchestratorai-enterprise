/// <reference types="vite/client" />

interface ImportMetaEnv {
  readonly VITE_API_BASE_URL: string;
  readonly VITE_API_PROXY_TARGET?: string;
  readonly VITE_AUTH_PROVIDER?: string;
  readonly VITE_PLATFORM_WEB_PORT?: string;
  // Demo login autofill — see modules/auth/LoginPage.vue
}

interface ImportMeta {
  readonly env: ImportMetaEnv;
}
