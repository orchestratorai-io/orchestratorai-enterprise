import { writeFile } from 'node:fs/promises';
import { NestFactory } from '@nestjs/core';
import type { NestExpressApplication } from '@nestjs/platform-express';
import { AppModule } from './app.module';
import { configureApplication } from './app-bootstrap';

function readRequiredPort(listenerFile: string | undefined, host: string | undefined): number {
  const rawPort = process.env.PLATFORM_API_PORT;

  if (!rawPort) {
    throw new Error('PLATFORM_API_PORT is required for the unified platform API.');
  }

  const port = Number(rawPort);

  if (rawPort === '0' && listenerFile && host === '127.0.0.1') return 0;
  if (listenerFile !== undefined || !Number.isInteger(port) || port <= 0) {
    throw new Error(`PLATFORM_API_PORT must be positive, or 0 with a loopback host and listener file. Received: ${rawPort}`);
  }

  return port;
}

async function bootstrap(): Promise<void> {
  const listenerFile = process.env.PLATFORM_API_LISTENER_FILE;
  const host = process.env.PLATFORM_API_HOST;
  const port = readRequiredPort(listenerFile, host);
  const app = await NestFactory.create<NestExpressApplication>(AppModule, {
    bodyParser: false,
  });
  configureApplication(app);

  if (host === undefined) {
    await app.listen(port);
  } else {
    await app.listen(port, host);
  }
  if (listenerFile !== undefined) {
    await writeFile(listenerFile, await app.getUrl(), { flag: 'wx', mode: 0o600 });
  }
}

void bootstrap();
