# MoonBranch · 可复现的 PostgreSQL 测试数据分支

从一条业务记录出发，把**复现问题需要的关联数据**做成可校验、可重放的制品。用同一份制品在本机、CI 或迁移验证环境中恢复相同的测试输入。

```text
JSON 配方 + PostgreSQL 一致性快照
  → 根记录 + 外键闭包 + 显式子表扩展
  → 带 SHA-256 的 JSON 制品
  → 空的、已迁移的开发数据库
```

- **故障复现**：以发生故障的一笔订单为根，保留它的客户和明细，排除同一客户的其他订单。
- **PR 回归测试**：在 CI 中固定同一份小型测试数据，避免测试依赖共享数据库里的实时内容。
- **迁移验证**：把同一制品分别写入施加了旧版和新版迁移的临时库，检查约束兼容性，再运行自己的业务测试。

## 安装与快速开始

需要 [MoonBit CLI](https://www.moonbitlang.com/download/)（`moonc` 不低于 0.10.14，建议使用最新版；本地验证为 0.10.20）、Node.js ≥ 22.4、PostgreSQL 和 `psql`。CI 覆盖 PostgreSQL 16 和 18。

```bash
git clone https://github.com/zlhahaha/MoonBranch.git
cd MoonBranch
moon build --target js --release cmd/main
node bin/moonbranch.mjs --help
```

用本地开发 PostgreSQL 演示。以下命令假定当前连接用户可创建数据库，且两个库名尚未使用。用 libpq 的 `PGHOST`、`PGPORT`、`PGUSER`、`PGPASSFILE` 等配置连接；不要把密码写入配方。

```bash
createdb moonbranch_demo_source
createdb moonbranch_demo_target
psql -X -v ON_ERROR_STOP=1 -d moonbranch_demo_source -f examples/shop/schema.sql -f examples/shop/seed.sql
psql -X -v ON_ERROR_STOP=1 -d moonbranch_demo_target -f examples/shop/schema.sql

MOONBRANCH_SOURCE=moonbranch_demo_source node bin/moonbranch.mjs capture examples/shop/recipe.json shop.branch.json
node bin/moonbranch.mjs verify shop.branch.json
MOONBRANCH_TARGET=moonbranch_demo_target node bin/moonbranch.mjs rehearse shop.branch.json
MOONBRANCH_TARGET=moonbranch_demo_target node bin/moonbranch.mjs restore shop.branch.json
psql -X -d moonbranch_demo_target -c 'SELECT tenant, id FROM shop.orders;'
```

PowerShell 中用 `$env:MOONBRANCH_SOURCE = 'moonbranch_demo_source'` 或 `$env:MOONBRANCH_TARGET = 'moonbranch_demo_target'` 单独设置环境变量，再运行相同的 `node` 命令。

示例恢复 **1 位客户、1 笔订单、2 件明细**。电子邮件替换成测试值，联系备注置空。`verify` 离线校验摘要、引用闭包和遮盖规则。`restore` 核对目标表和外键，以一个事务恢复；任一步失败会回滚。输出路径已存在时，`capture` 拒绝覆盖。

## MoonBit 库

从仓库根目录运行下面的工单示例，只需要 MoonBit 和 Node.js。示例调用库的公开接口，从内存快照选取工单 `T42`。输出包含该工单和负责人 `U1`，邮箱为 `null`，另一张属于同一人的工单 `T11` 被排除。[示例源码](examples/offline/main.mbt)

```bash
moon run examples/offline
```

其他 MoonBit 项目可以从 Mooncakes 安装此库。

```bash
moon add zlhahaha/moonbranch@0.3.1
```

在调用方 `moon.pkg` 引入 `"zlhahaha/moonbranch" @branch`。`parse_spec`、`parse_dataset` 读取输入；`slice` 和 `verify_branch` 不依赖数据库连接。需要接入自己的 PostgreSQL 客户端时，可用 `capture_sql`、`check_capture_size` 和 `restore_sql`。完整签名见 [公开接口](pkg.generated.mbti)。Node 只负责进程、文件和 SHA-256。

## 范围与数据处理

- 首版面向已有**经批准的开发或预生产样本库**。配方显式声明表、列、主外键、根、子边和遮盖项。`capture` 不会自动查找个人信息；未遮盖字段、主键和根键仍可能敏感。制品经审查后再共享。SHA-256 用于检测内容意外变更，不能代替签名或加密。
- 默认在 PostgreSQL 内找出可达记录，只传回入选行；显式子表关系建议对对应外键列建立索引。`capture --scan` 保留每表 50,000 行上限的参考实现。CLI 单个进程输出及制品限 64 MiB。`max_rows` 超出时拒绝产出，不截断外键闭包。项目不提供流式导出、云数据库分支或持续同步。
- `rehearse` 在空测试库执行实际写入并验证延迟约束，成功也回滚。失败时 CLI 只显示 SQLSTATE（如 PostgreSQL 返回），不打印可能包含输入值的数据库错误详情。回滚保护表数据；数据库日志或序列等非事务性副作用不在此保证内。
- 支持同一 schema 普通表、受支持的主键类型及指向声明主键的 `MATCH SIMPLE` 外键。目标库须先执行应用迁移，指定表为空。首版不搬运 DDL，不重置序列，不运行目标用户触发器。[详细配方与兼容性](docs/recipe.md)。

## 验证与出处

**开源后端迁移案例 · Umami。** 用 Umami 的 PostgreSQL 原始迁移脚本给历史页面事件补写访问 ID。MoonBranch 提取的 4 条事件保留了完整样本库中同一站点的 3 个访问分组。另取 1 条缺少时间的事件，即可重现原迁移的 `23502` 错误及事务回滚。[复现步骤与实测结果](examples/umami/README.md)

用 PostgreSQL 自带的 `pgbench` 复现一笔交易。配置好可创建临时库的测试账号并构建 CLI 后，运行以下命令。它从 100,011 条账户、柜员和网点记录中取出这笔交易涉及的 3 条，再分别在完整库和恢复后的库上运行相同交易，核对交易明细及三个余额。示例自行创建并清理两个临时库。需要 `pgbench` 和 `psql` 均在 PATH 中。

```bash
node examples/pgbench/replay.mjs
```

```bash
moon fmt --check
moon check --deny-warn
moon test --deny-warn
moon build --target js --release --deny-warn cmd/main
# 仅在隔离的测试实例使用；测试账户需要 CREATEDB。
node scripts/integration.mjs
```

集成测试覆盖一致性、关联范围、遮盖、篡改检测、外键变化、复合键、跨表循环、重复恢复拒绝、迁移预演与事务回滚。[评审复现步骤](docs/acceptance.md) · [命令行工作流](docs/workflows.md) · [设计与相近项目](docs/design.md)。许可证见 [Apache-2.0](LICENSE)。
