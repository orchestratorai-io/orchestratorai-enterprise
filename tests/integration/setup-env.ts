import { config } from 'dotenv';
import { resolve } from 'path';

// The disposable fixture supplies its complete environment.
if (process.env.ENV_FILES_DISABLED !== 'true') {
  config({ path: resolve(__dirname, '../../.env'), quiet: true });
  config({ path: resolve(__dirname, '../../.env.secrets'), quiet: true });
}
