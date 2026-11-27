import vue from '@vitejs/plugin-vue';
import path from 'path';
import { defineConfig, loadEnv } from 'vite';

function readRequiredPort(env: Record<string, string>): number {
  const rawPort = env.VITE_PLATFORM_WEB_PORT;

  if (!rawPort) {
    throw new Error('VITE_PLATFORM_WEB_PORT is required for the unified platform web app.');
  }

  const port = Number(rawPort);

  if (!Number.isInteger(port) || port <= 0) {
    throw new Error(`VITE_PLATFORM_WEB_PORT must be a positive integer. Received: ${rawPort}`);
  }

  return port;
}

function readRequiredApiBaseUrl(env: Record<string, string>): string {
  const apiBaseUrl = env.VITE_API_BASE_URL;

  if (!apiBaseUrl) {
    throw new Error('VITE_API_BASE_URL is required for the unified platform web app.');
  }

  return apiBaseUrl;
}

function readRequiredDevProxyTarget(apiBaseUrl: string): string {
  if (apiBaseUrl !== '/api') {
    throw new Error('VITE_API_BASE_URL must be /api when running the Vite dev server.');
  }

  const proxyTarget = process.env.VITE_API_PROXY_TARGET;

  if (!proxyTarget) {
    throw new Error('VITE_API_PROXY_TARGET is required when running the Vite dev server.');
  }

  if (!proxyTarget.startsWith('http://') && !proxyTarget.startsWith('https://')) {
    throw new Error('VITE_API_PROXY_TARGET must be an absolute URL when running the Vite dev server.');
  }

  return proxyTarget;
}

export default defineConfig(({ command, mode }) => {
  const env = loadEnv(mode, path.resolve(import.meta.dirname, '../../'), 'VITE_');
  const webPort = readRequiredPort(env);
  const apiBaseUrl = readRequiredApiBaseUrl(env);
  const devProxyTarget = command === 'serve' ? readRequiredDevProxyTarget(apiBaseUrl) : undefined;

  return {
    base: '/',
    define: {
      __BUNDLED_DEV__: false,
    },
    plugins: [vue()],
    envDir: path.resolve(import.meta.dirname, '../../'),
    resolve: {
      alias: {
        '@': path.resolve(import.meta.dirname, './src'),
        '@orchestratorai/ui': path.resolve(import.meta.dirname, '../../packages/ui'),
      },
      preserveSymlinks: true,
    },
    server: {
      port: webPort,
      host: true,
      allowedHosts: true,
      proxy: {
        '/api': {
          target: devProxyTarget,
          changeOrigin: true,
          rewrite: (requestPath) => requestPath.replace(/^\/api/, ''),
        },
      },
    },
    build: {
      sourcemap: true,
      cssCodeSplit: true,
      cssMinify: 'esbuild',
      assetsDir: 'assets',
      chunkSizeWarningLimit: 1500,
      rolldownOptions: {
        checks: {
          pluginTimings: false,
        },
        output: {
          codeSplitting: {
            groups: [
              {
                name: 'vendor-ionic',
                test: (id) => id.includes('node_modules/@ionic') || id.includes('node_modules/ionicons'),
                priority: 100,
                minSize: 0,
              },
              {
                name: 'vendor-vue',
                test: (id) => id.includes('node_modules/vue') || id.includes('node_modules/pinia'),
                priority: 90,
                minSize: 0,
              },
              {
                name: 'vendor-platform',
                test: (id) => id.includes('node_modules/axios') || id.includes('node_modules/@capacitor'),
                priority: 80,
                minSize: 0,
              },
            ],
          },
        },
      },
    },
    test: {
      globals: true,
      environment: 'jsdom',
      include: ['src/**/*.spec.ts', 'src/**/*.test.ts'],
      exclude: ['node_modules/**', 'dist/**'],
      // transport-types' ESM build uses extensionless imports, which the app
      // bundler resolves; tests transform it the same way instead of loading
      // it with Node's stricter ESM resolver.
      server: { deps: { inline: ['@orchestrator-ai/transport-types'] } },
      setupFiles: ['./src/test/setup.ts'],
    },
  };
});
