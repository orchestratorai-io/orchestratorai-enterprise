import { taskRecordArraySchema, taskRecordSchema } from './evaluation.schemas';

it('preserves stored task metadata, nested string-keyed records and extra fields', () => {
  const record = {
    id: 'task-1',
    metadata: { '10': 'priority', labels: ['draft', 'review'] },
    deliverable_metadata: {},
    evaluation: { evaluation_details: { note: null, counts: { passed: 2 } } },
    llm_metadata: { originalLLMSelection: { cidafmOptions: { temperature: 0.2 } } },
    response_metadata: { extra: { source: 'fixture' } },
    extra: true,
  };

  expect(taskRecordSchema.parse(record)).toEqual(record);
  expect(taskRecordArraySchema.parse([{ id: 'task-2', metadata: null }, { id: 'task-3' }]))
    .toEqual([{ id: 'task-2', metadata: null }, { id: 'task-3' }]);
});

it.each([
  { metadata: ['unexpected'] },
  { deliverable_metadata: 'unexpected' },
  { evaluation: { evaluation_details: false } },
  { llm_metadata: { originalLLMSelection: { cidafmOptions: ['unexpected'] } } },
])('rejects a non-record value in %j', (invalidFields) => {
  expect(taskRecordSchema.safeParse({ id: 'task-1', ...invalidFields }).success).toBe(false);
});
