import assert from 'node:assert/strict';
import { emptyCheckpoint } from '@langchain/langgraph-checkpoint';
import { PostgresSaver } from '@langchain/langgraph-checkpoint-postgres';
import { Pool } from 'pg';

const operation = process.argv[2];
assert.ok(operation === 'write' || operation === 'read');

const pool = new Pool({ options: '-c role=orchestrator_app' });
const config = { configurable: { thread_id: 'cloud-sql-fixture', checkpoint_ns: '' } };
try {
  const { rows } = await pool.query('SELECT current_user AS login');
  assert.equal(rows[0].login, 'orchestrator_app');
  const saver = new PostgresSaver(pool);
  await saver.setup();

  if (operation === 'write') {
    const checkpoint = emptyCheckpoint();
    checkpoint.channel_values = { fixture: 'retained' };
    checkpoint.channel_versions = { fixture: 1 };
    await saver.put(config, checkpoint, { source: 'input', step: 0, parents: {} }, { fixture: 1 });
  }
  const checkpoint = await saver.getTuple(config);
  assert.equal(checkpoint?.checkpoint.channel_values.fixture, 'retained');
  console.log(`Pinned LangGraph runtime setup and checkpoint ${operation} passed.`);
} finally {
  await pool.end();
}
