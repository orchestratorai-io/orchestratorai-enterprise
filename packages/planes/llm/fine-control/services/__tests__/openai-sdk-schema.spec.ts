import OpenAI from 'openai';
import { zodResponseFormat } from 'openai/helpers/zod';
import { z } from 'zod';
import { openAIChatCompletionSchema } from '../../types/provider-schemas';

it('sends and parses a Zod 4 response schema through the installed SDK', async () => {
  const schema = z.object({
    answer: z.string(),
    items: z.array(z.object({ label: z.string(), note: z.string().nullable() })),
  });
  const result = { answer: 'Available', items: [{ label: 'Bottle', note: null }] };
  const fetchCompletion = jest.fn(async (_url: RequestInfo | URL, _init?: RequestInit) =>
    Response.json({
      id: 'fixture-completion',
      object: 'chat.completion',
      created: 0,
      model: 'fixture-model',
      choices: [
        {
          index: 0,
          finish_reason: 'stop',
          message: { role: 'assistant', content: JSON.stringify(result), refusal: null },
        },
      ],
    }),
  );
  const client = new OpenAI({
    apiKey: 'fixture-key',
    baseURL: 'http://127.0.0.1:1/v1',
    fetch: fetchCompletion,
    maxRetries: 0,
  });

  const completion = await client.chat.completions.parse({
    model: 'fixture-model',
    messages: [{ role: 'user', content: 'List products' }],
    response_format: zodResponseFormat(schema, 'product_result'),
  });

  expect(fetchCompletion).toHaveBeenCalledTimes(1);
  const request = fetchCompletion.mock.calls[0][1];
  expect(JSON.parse(String(request?.body))).toMatchObject({
    response_format: {
      type: 'json_schema',
      json_schema: {
        name: 'product_result',
        strict: true,
        schema: {
          type: 'object',
          required: ['answer', 'items'],
          additionalProperties: false,
          properties: {
            answer: { type: 'string' },
            items: {
              type: 'array',
              items: {
                type: 'object',
                required: ['label', 'note'],
                additionalProperties: false,
              },
            },
          },
        },
      },
    },
  });
  expect(completion.choices[0]?.message.parsed).toEqual(result);
  expect(openAIChatCompletionSchema.parse(completion).choices[0]?.message.content)
    .toBe(JSON.stringify(result));
});
