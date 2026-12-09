import 'fake_backend.dart';

const String kDemoProjectId = 'crm';

/// Project detail payload for [kDemoProjectId] with every integration on.
Map<String, dynamic> demoProjectJson({bool preview = true}) {
  return {
    'id': kDemoProjectId,
    'project_name': 'Studio CRM',
    'project_description': 'Client pipeline, invoices and a weekly digest.',
    'created_at': '2026-11-01T08:00:00Z',
    'updated_at': '2026-12-06T17:10:00Z',
    'user_id': 42,
    'project_port': 3000,
    'emoji': null,
    'tags': ['internal'],
    'status': 'active',
    'latest_preview_url': preview ? 'https://crm.preview.example.com' : null,
    'analytics_enabled': true,
    'analytics_id': 'web_1',
    'project_database_id': 7,
    'project_pay_id': 'pay_1',
    'vercel_prod_domain': 'crm.example.com',
    'latest_prod_deployment_url': 'https://crm.example.com',
    'workspace_current_branch': 'dev',
    'repository_current_branch': 'dev',
    'repository_platform': 'github',
    'repository_full_name': 'studio/crm',
    'repository_owner': 'studio',
    'repository_name': 'crm',
    'repository_default_branch': 'main',
    'repository_is_private': true,
  };
}

Map<String, dynamic> _history(
  int id,
  String direction,
  String type,
  String at, {
  String? text,
  Object? payload,
}) {
  return {
    'id': id,
    'project_id': kDemoProjectId,
    'direction': direction,
    'message_type': type,
    'message_text': text,
    'payload': payload,
    'created_at': at,
  };
}

Map<String, dynamic> _assistant(List<Map<String, dynamic>> blocks) {
  return {
    'type': 'assistant',
    'session_id': 'sess_1',
    'message': {'role': 'assistant', 'content': blocks},
  };
}

const String demoLongCode = '''
import { z } from "zod";

export const invoiceSchema = z.object({
  clientId: z.string().uuid(),
  dueDate: z.coerce.date(),
  lines: z.array(z.object({ description: z.string().min(1), quantity: z.number().int().positive(), unitPriceCents: z.number().int().nonnegative() })).min(1),
  notes: z.string().max(2000).optional(),
});

export function totalCents(invoice: z.infer<typeof invoiceSchema>) {
  return invoice.lines.reduce((sum, line) => sum + line.quantity * line.unitPriceCents, 0);
}''';

/// A finished conversation: prompt, markdown answer with a list and a long
/// code block, a tool call with its result, a failed tool, an error row and
/// a second prompt.
List<Map<String, dynamic>> demoChatHistory({bool zh = false}) {
  final prompt = zh
      ? '给发票页面加上表单校验，金额不能为负数，并且在保存前显示合计。'
      : 'Add form validation to the invoice page: amounts must not be '
            'negative, and show the total before saving.';
  final answer = zh
      ? '已完成，这次改动包括：\n\n'
            '1. 新增 `invoiceSchema`，校验客户、到期日和每一行明细\n'
            '2. 保存按钮上方显示**合计金额**\n'
            '3. 金额为负数时在该行下方提示错误\n\n'
            '- 没有改动数据库结构\n'
            '- 现有发票不受影响\n\n'
            '```ts\n$demoLongCode\n```\n\n'
            '详见 [校验文档](https://zod.dev)。'
      : 'Done. This change includes:\n\n'
            '1. A new `invoiceSchema` that validates the client, due date '
            'and every line item\n'
            '2. The **invoice total** shown above the save button\n'
            '3. An inline error under any line with a negative amount\n\n'
            '- No database schema changes\n'
            '- Existing invoices are not affected\n\n'
            '```ts\n$demoLongCode\n```\n\n'
            'See the [validation docs](https://zod.dev) for details.';
  final followUp = zh ? '再帮我把预览重新部署一下' : 'Now redeploy the preview for me';
  final error = zh
      ? '预览部署失败：构建在 `pnpm build` 阶段退出，退出码 1'
      : 'Preview deployment failed: the build exited during `pnpm build` '
            'with code 1';
  return [
    _history(
      1,
      'user',
      'prompt',
      '2026-12-08T09:30:00Z',
      text: prompt,
      payload: {'prompt': prompt, 'session_id': 'sess_1', 'model': 'gpt-5'},
    ),
    _history(
      2,
      'assistant',
      'assistant',
      '2026-12-08T09:30:05Z',
      payload: _assistant([
        {
          'type': 'tool_use',
          'id': 'tool_1',
          'name': 'Read',
          'input': {'file_path': '/workspace/app/invoices/new/page.tsx'},
        },
      ]),
    ),
    _history(
      3,
      'assistant',
      'user',
      '2026-12-08T09:30:06Z',
      payload: {
        'type': 'user',
        'session_id': 'sess_1',
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'tool_1',
              'content': 'export default function NewInvoicePage() { ... }',
            },
          ],
        },
      },
    ),
    _history(
      4,
      'assistant',
      'assistant',
      '2026-12-08T09:30:10Z',
      payload: _assistant([
        {
          'type': 'tool_use',
          'id': 'tool_2',
          'name': 'Bash',
          'input': {
            'command':
                'pnpm vitest run app/invoices --reporter=dot && pnpm tsc '
                '--noEmit -p tsconfig.json',
            'description': 'Run invoice tests and type-check',
          },
        },
      ]),
    ),
    _history(
      5,
      'assistant',
      'user',
      '2026-12-08T09:30:20Z',
      payload: {
        'type': 'user',
        'session_id': 'sess_1',
        'message': {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'tool_2',
              'content':
                  ' ✓ app/invoices/schema.test.ts (6 tests) 41ms\n'
                  ' Test Files  1 passed (1)\n      Tests  6 passed (6)',
            },
          ],
        },
      },
    ),
    _history(
      6,
      'assistant',
      'assistant',
      '2026-12-08T09:30:40Z',
      payload: _assistant([
        {'type': 'text', 'text': answer},
      ]),
    ),
    _history(
      7,
      'user',
      'prompt',
      '2026-12-08T09:32:00Z',
      text: followUp,
      payload: {'prompt': followUp, 'session_id': 'sess_1', 'model': 'gpt-5'},
    ),
    _history(
      8,
      'assistant',
      'error',
      '2026-12-08T09:32:30Z',
      payload: {'type': 'error', 'session_id': 'sess_1', 'message': error},
    ),
  ];
}

List<Map<String, dynamic>> _series(List<int> values) {
  return [
    for (var i = 0; i < values.length; i++)
      {
        'x': '2026-12-${(i + 2).toString().padLeft(2, '0')}T00:00:00Z',
        'y': values[i],
      },
  ];
}

Map<String, dynamic> _commit(String sha, String message, String date) {
  return {
    'sha': sha,
    'message': message,
    'author': 'maker',
    'date': date,
    'stats': {'additions': 42, 'deletions': 7, 'total': 49},
  };
}

/// Backend with one fully provisioned project and plausible data behind
/// every project tab and the chat screen.
FakeBackend demoBackend({
  bool preview = true,
  bool zh = false,
  List<Map<String, dynamic>>? history,
  Object? workspaceStatus,
}) {
  final backend = FakeBackend();
  const id = kDemoProjectId;

  backend.get('/api/projects/$id', (_) => demoProjectJson(preview: preview));

  // Chat
  backend.get(
    '/api/workspace/status',
    (_) =>
        workspaceStatus ??
        {'status': 'RUNNING', 'ip': '10.0.0.8', 'port': 8080},
  );
  backend.post(
    '/api/workspace/discover',
    (_) =>
        workspaceStatus ??
        {'status': 'RUNNING', 'ip': '10.0.0.8', 'port': 8080},
  );
  backend.get('/api/model-config', (_) {
    return {
      'model': 'gpt-5',
      'available_models': [
        {'id': 'gpt-5', 'name': 'GPT-5'},
        {'id': 'claude-sonnet-4-5', 'name': 'Claude Sonnet 4.5'},
      ],
    };
  });
  backend.get(
    '/api/projects/$id/history',
    (_) => history ?? demoChatHistory(zh: zh),
  );
  backend.get('/api/projects/$id/sessions/active', (_) => null);
  backend.post('/api/projects/$id/sessions/execute', (_) {
    return {'session_id': 'sess_2', 'status': 'running'};
  });
  backend.get('/api/projects/storage/$id/structure', (_) {
    return {
      'name': id,
      'path': '',
      'type': 'directory',
      'children': [
        {
          'name': 'app',
          'path': 'app',
          'type': 'directory',
          'children': [
            {'name': 'page.tsx', 'path': 'app/page.tsx', 'type': 'file'},
            {'name': 'layout.tsx', 'path': 'app/layout.tsx', 'type': 'file'},
          ],
        },
        {'name': 'package.json', 'path': 'package.json', 'type': 'file'},
        {'name': 'README.md', 'path': 'README.md', 'type': 'file'},
      ],
    };
  });

  // Environment
  backend.get('/api/projects/$id/env-vars', (_) {
    Map<String, dynamic> v(int i, String key, String env, {String? desc}) => {
      'id': i,
      'key': key,
      'value_preview': 'sk_••••••••4f2a',
      'description': desc,
      'environment': env,
      'is_sensitive': true,
      'created_at': '2026-11-02T08:00:00Z',
      'updated_at': '2026-12-01T08:00:00Z',
    };
    return [
      v(1, 'DATABASE_URL', 'development'),
      v(
        2,
        'STRIPE_SECRET_KEY',
        'production',
        desc: 'Live key used by the checkout and the invoice webhook',
      ),
      v(3, 'NEXT_PUBLIC_ANALYTICS_WEBSITE_ID', 'preview'),
      v(4, 'RESEND_API_KEY', 'development', desc: 'Order emails'),
    ];
  });
  backend.get('/api/projects/$id/env-vars/production-status', (_) {
    return {'status': 'ready', 'database_project_name': 'crm-prod'};
  });

  // Database
  backend.get('/api/projects/$id/db/branches', (_) {
    return [
      {'id': 'br_main', 'name': 'main'},
      {'id': 'br_dev', 'name': 'dev'},
    ];
  });
  backend.get('/api/projects/$id/db/schema', (_) {
    Map<String, dynamic> col(String name, String type, {bool pk = false}) => {
      'name': name,
      'data_type': type,
      'is_nullable': !pk,
      'is_primary_key': pk,
    };
    return {
      'tables': [
        {
          'schema': 'public',
          'name': 'clients',
          'kind': 'table',
          'row_count': 128,
          'primary_key': ['id'],
          'columns': [
            col('id', 'uuid', pk: true),
            col('name', 'text'),
            col('email', 'text'),
            col('created_at', 'timestamp with time zone'),
          ],
          'foreign_keys': <Object>[],
        },
        {
          'schema': 'public',
          'name': 'invoices',
          'kind': 'table',
          'row_count': 2417,
          'primary_key': ['id'],
          'columns': [
            col('id', 'uuid', pk: true),
            col('client_id', 'uuid'),
            col('total_cents', 'integer'),
            col('due_date', 'date'),
            col('status', 'text'),
          ],
          'foreign_keys': <Object>[],
        },
        {
          'schema': 'public',
          'name': 'invoice_line_items_with_a_long_name',
          'kind': 'table',
          'row_count': 9031,
          'primary_key': ['id'],
          'columns': [
            col('id', 'uuid', pk: true),
            col('invoice_id', 'uuid'),
            col('description', 'text'),
          ],
          'foreign_keys': <Object>[],
        },
      ],
    };
  });
  backend.get(RegExp('^/api/projects/$id/db/tables/'), (_) {
    return [
      {
        'id': '6f1c0a52-0d3b-4c57-9e0e-2a6f3b1d7c11',
        'name': 'Northwind Studio',
        'email': 'hello@northwind.example',
        'created_at': '2026-11-03T10:12:00Z',
      },
      {
        'id': '0b8e7d21-5a44-4e0c-8a35-91f2c6d4e220',
        'name': 'Paper & Ink',
        'email': 'billing@paperink.example',
        'created_at': '2026-11-09T15:40:00Z',
      },
    ];
  });
  backend.get('/api/migrations/history/$id', (_) {
    return {
      'plans': [
        {
          'id': 'plan_12',
          'intent': 'Add due_date to invoices',
          'status': 'completed',
          'created_at': '2026-12-02T11:00:00Z',
          'job_count': 2,
          'jobs': [
            {
              'id': 'job_1',
              'stage': 'shadow',
              'status': 'completed',
              'created_at': '2026-12-02T11:00:10Z',
              'statement_count': 1,
            },
            {
              'id': 'job_2',
              'stage': 'apply',
              'status': 'completed',
              'created_at': '2026-12-02T11:00:40Z',
              'statement_count': 1,
            },
          ],
        },
      ],
    };
  });

  // Payment
  backend.get('/api/projects/$id/pay/dashboard/metrics', (_) {
    return {
      'total_revenue': 18432.5,
      'total_transactions': 312,
      'conversion_rate': 4.8,
      'active_customers': 97,
      'period': '30d',
    };
  });
  backend.get('/api/projects/$id/pay/products', (_) {
    return [
      {
        'id': 'prod_1',
        'name': 'Studio plan',
        'description': 'Unlimited clients and invoices for one studio',
        'price': 29.0,
        'currency': 'USD',
        'is_active': true,
        'created_at': '2026-11-05T08:00:00Z',
      },
      {
        'id': 'prod_2',
        'name': 'Agency plan with priority support and onboarding',
        'description': 'Up to 25 seats',
        'price': 149.0,
        'currency': 'USD',
        'is_active': false,
        'created_at': '2026-11-06T08:00:00Z',
      },
    ];
  });
  backend.get('/api/projects/$id/pay/transactions', (_) {
    return [
      {
        'id': 'txn_901',
        'product_id': 'prod_1',
        'product_name': 'Studio plan',
        'amount': 29.0,
        'currency': 'USD',
        'status': 'success',
        'customer_email': 'hello@northwind.example',
        'created_at': '2026-12-07T10:00:00Z',
        'payment_method': 'card',
      },
      {
        'id': 'txn_900',
        'product_id': 'prod_2',
        'product_name': 'Agency plan with priority support and onboarding',
        'amount': 149.0,
        'currency': 'USD',
        'status': 'success',
        'customer_email': 'accounts-payable@a-very-long-company.example',
        'created_at': '2026-12-05T16:20:00Z',
        'payment_method': 'card',
      },
    ];
  });

  // Deploy
  Map<String, dynamic> deployment(
    String depId,
    String env,
    String status,
    String at,
    String message,
  ) => {
    'id': depId,
    'environment': env,
    'status': status,
    'started_at': at,
    'completed_at': at,
    'created_at': at,
    'url': 'https://crm-$depId.example.com',
    'vercel_deployment_url': 'https://crm-$depId.example.com',
    'git_branch': env == 'production' ? 'main' : 'dev',
    'git_commit_sha': '9f3c2ab41d7e',
    'git_commit_message': message,
    'git_commit_author': 'maker',
    'deployed_by': 'maker',
  };
  backend.get(RegExp('^/api/deployment/$id/(history|deployments)'), (_) {
    return {
      'deployments': [
        deployment(
          'dep_31',
          'preview',
          'success',
          '2026-12-08T09:31:00Z',
          'Validate invoice amounts and show the total before saving',
        ),
        deployment(
          'dep_30',
          'production',
          'success',
          '2026-12-06T17:10:00Z',
          'Weekly digest email',
        ),
        deployment(
          'dep_29',
          'preview',
          'failed',
          '2026-12-05T12:00:00Z',
          'Client pipeline board',
        ),
      ],
    };
  });
  backend.get('/api/deployment/$id/domains', (_) {
    return {
      'platform_domain': 'crm.example.com',
      'domains': [
        {
          'id': 1,
          'domain': 'crm.studio-northwind.com',
          'status': 'active',
          'is_primary': true,
          'verified_at': '2026-11-20T08:00:00Z',
          'created_at': '2026-11-19T08:00:00Z',
        },
        {
          'id': 2,
          'domain': 'invoices.studio-northwind.com',
          'status': 'pending_dns',
          'is_primary': false,
          'created_at': '2026-12-01T08:00:00Z',
          'verification': [
            {
              'type': 'CNAME',
              'domain': 'invoices',
              'value': 'cname.vercel-dns.com',
            },
          ],
        },
      ],
    };
  });
  backend.get('/api/deployment/$id/release-preflight', (_) {
    return {
      'first_release': false,
      'database': {'status': 'ready'},
      'variables': <Object>[],
    };
  });
  backend.get('/api/deployment/$id/preview/status', (_) {
    return {'status': 'success', 'url': 'https://crm.preview.example.com'};
  });
  backend.get('/api/github-ops/$id/branches', (_) {
    return [
      {'name': 'main'},
      {'name': 'dev'},
    ];
  });
  backend.get('/api/github-ops/$id/commits', (_) {
    return [
      _commit(
        '9f3c2ab41d7e8c0a',
        'Validate invoice amounts and show the total before saving',
        '2026-12-08T09:30:50Z',
      ),
      _commit(
        '51b07ce2aa90f3d1',
        'Weekly digest email',
        '2026-12-06T17:00:00Z',
      ),
      _commit(
        'c7d1e09b63f24a55',
        'Client pipeline board',
        '2026-12-05T11:50:00Z',
      ),
    ];
  });
  backend.get(RegExp('^/api/github-ops/$id/commits/[^/]+/diff\$'), (_) {
    return {
      'sha': '9f3c2ab41d7e8c0a',
      'stats': {'additions': 42, 'deletions': 7, 'total': 49},
      'files': [
        {
          'filename': 'app/invoices/schema.ts',
          'status': 'added',
          'additions': 30,
          'deletions': 0,
          'changes': 30,
          'patch':
              '@@ -0,0 +1,3 @@\n+import { z } from "zod";\n+\n+export const invoiceSchema = z.object({});',
        },
      ],
    };
  });
  backend.post('/api/github-ops/$id/merge-check', (_) {
    return {'mergeable': true, 'status': 'clean'};
  });

  // Analytics
  backend.get('/api/analytics/$id/tracking-code', (_) {
    return {
      'website_id': 'web_1',
      'tracking_code':
          '<script defer src="https://analytics.example.com/script.js" '
          'data-website-id="web_1"></script>',
    };
  });
  backend.get(RegExp('^/api/analytics/'), (request) {
    final path = request.url.path;
    if (path.endsWith('/active')) return {'x': 7, 'visitors': 7};
    if (path.endsWith('/pageviews')) {
      return {
        'pageviews': _series([120, 180, 160, 240, 310, 280, 356]),
        'sessions': _series([60, 82, 75, 110, 150, 131, 170]),
      };
    }
    if (path.contains('/metrics')) {
      return [
        {'x': '/', 'y': 812},
        {'x': '/invoices', 'y': 431},
        {'x': '/clients/northwind-studio/overview', 'y': 216},
        {'x': '/pricing', 'y': 187},
      ];
    }
    if (path.endsWith('/sessions')) {
      return {
        'data': [
          {
            'id': 's1',
            'browser': 'chrome',
            'os': 'Android',
            'device': 'mobile',
            'country': 'SG',
            'visits': 3,
            'views': 9,
          },
        ],
        'count': 1,
      };
    }
    if (path.endsWith('/realtime')) {
      return {
        'visitors': 7,
        'urls': {'/': 4, '/invoices': 3},
      };
    }
    if (path.endsWith('/events') || path.contains('/events/')) {
      return <Object>[];
    }
    return {
      'pageviews': 1646,
      'visitors': 538,
      'visits': 778,
      'sessions': 778,
      'bounces': 301,
      'totaltime': 51240,
    };
  });

  // Storage
  backend.get('/api/projects/$id/integrations/storage-status', (_) {
    return {
      'enabled': true,
      'provisioned': true,
      'usage': {
        'storedBytes': 48234496,
        'downloadBytes': 913408000,
        'writeOps': 1289,
        'readOps': 48210,
      },
      'billing': {'lastUsageSyncedAt': '2026-12-08T08:00:00Z'},
    };
  });
  backend.get('/api/projects/$id/integrations/storage-files', (_) {
    return {
      'files': [
        {
          'id': 'f1',
          'originalName': 'invoice-2026-12-northwind-studio-final-v3.pdf',
          'mimeType': 'application/pdf',
          'size': 482113,
          'createdAt': '2026-12-07T10:00:00Z',
        },
        {
          'id': 'f2',
          'originalName': 'logo.png',
          'mimeType': 'image/png',
          'size': 20480,
          'createdAt': '2026-11-12T10:00:00Z',
        },
      ],
    };
  });

  // Overview
  backend.get('/api/community/projects/$id/post', (_) => null);

  return backend;
}
