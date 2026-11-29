import { convertToOpenAITool } from '@langchain/core/utils/function_calling';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import { createMockExecutionContext } from '@orchestrator-ai/transport-types';
import { DATABASE_SERVICE } from '@orchestratorai/planes/database';
import { LLMUsageReporterService } from '../../../services/llm-usage-reporter.service';
import { DescribeTableTool } from './describe-table.tool';
import { ListTablesTool } from './list-tables.tool';
import { SqlQueryTool } from './sql-query.tool';

it('exports the database tools with their required and optional inputs', async () => {
  const rawQuery = jest.fn();
  const module = await Test.createTestingModule({
    providers: [
      ConfigService,
      { provide: DATABASE_SERVICE, useValue: { rawQuery } },
      { provide: LLMUsageReporterService, useValue: {} },
      DescribeTableTool,
      ListTablesTool,
      SqlQueryTool,
    ],
  }).compile();

  const describeTable = module.get(DescribeTableTool).createTool();
  const listTables = module.get(ListTablesTool).createTool();
  const sql = module.get(SqlQueryTool);
  const executeSql = sql.createTool();
  const queryDatabase = sql.createNaturalLanguageTool(createMockExecutionContext());
  const schema = (tool: typeof describeTable) => convertToOpenAITool(tool).function;

  expect(schema(describeTable)).toMatchObject({
    name: 'describe_table',
    parameters: {
      properties: { tableName: { type: 'string' }, schema: { type: 'string' } },
      required: ['tableName'],
    },
  });
  expect(schema(listTables)).toMatchObject({
    name: 'list_tables',
    parameters: { properties: { schema: { type: 'string' } } },
  });
  expect(schema(listTables).parameters).not.toHaveProperty('required');
  expect(schema(executeSql)).toMatchObject({
    name: 'execute_sql',
    parameters: {
      properties: { sql: { type: 'string' }, params: { type: 'array' } },
      required: ['sql'],
    },
  });
  expect(schema(queryDatabase)).toMatchObject({
    name: 'query_database',
    parameters: {
      properties: { question: { type: 'string' }, tableContext: { type: 'string' } },
      required: ['question', 'tableContext'],
    },
  });
  await expect(executeSql.invoke({ params: [] })).rejects.toThrow();
  expect(rawQuery).not.toHaveBeenCalled();
});
