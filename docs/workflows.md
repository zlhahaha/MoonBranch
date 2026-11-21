# 0.3.0 工作流

先按 [README](../README.md) 构建和准备示例数据库。下面用 `node bin/moonbranch.mjs` 作为命令前缀。所有数据库运行验收用例都在隔离的临时库完成，样例数据为合成数据。

| 使用场景 | 命令 | 检查点 |
| --- | --- | --- |
| 从实际表结构准备配方 | `catalog` → `recipe` → `review-scope` / `preflight` | 目录只查元数据；表和列仍需明确批准。可检查不可达表、循环及下游索引缺失。 |
| 确定并冻结业务根 | `select-roots` → `capture` | 比较、区间和成员过滤只接受已选且没有遮盖的列；输出固定主键。两步是不同的数据库快照。 |
| 管控数据出库 | `check-policy` → `capture --policy` → `audit` | 白名单、常量替换、置空与每表上限。旧制品仍可能含敏感值；不要把密钥、原始标识或未经检查的制品上传。 |
| 准备回归夹具 | `normalize` / `partition` / `compose` / `project` / `reduce` | 对等配方可显式规范化；离线拆分或合并案例，以关系闭包拒绝不完整制品。精简只保证指定断言结果不变。 |
| 夹具演进 | `edit` / `diff` / `make-delta` / `apply-delta` / `merge` | 编辑检查前值；增量绑定输入输出摘要，可反向；三方合并遇到冲突不输出制品。补丁含原值和新值，按制品保护。 |
| 转交测试样本 | `export-csv` / `import-csv` / `rekey` | CSV bundle 保留引号、换行、空字符串和 SQL NULL。换号同步改选中主外键，但不保证匿名，且不支持任意复合键。 |
| 验收前检查 | `schema-diff` / `guard-types` / `plan-replay` / `estimate-replay` | 检查目标结构、可识别的转换、真实行依赖和写入规模；静态通过后仍需实际预演。字符预算使用十进制字符串。 |
| 迁移行为对照 | `observe` → `observation-diff` | 对同一制品在两个已迁移的空临时库执行插入、约束验证、聚合和回滚。只比对相同制品和探针定义。 |
| CI 门禁 | `contract` / `relationships` / `coverage` / `baseline` / `regression` | 失败或必需证据缺失时非零退出；未经签名的预演凭证只用于受信任构建流水线。 |

以下示例使用 README 生成的 `shop.branch.json`。创建两个新的空目标库并分别应用示例 schema，避免复用已经执行过 `restore` 的非空库。

```sh
createdb moonbranch_demo_baseline
createdb moonbranch_demo_candidate
psql -X -v ON_ERROR_STOP=1 -d moonbranch_demo_baseline -f examples/shop/schema.sql
psql -X -v ON_ERROR_STOP=1 -d moonbranch_demo_candidate -f examples/shop/schema.sql
MOONBRANCH_TARGET=moonbranch_demo_baseline node bin/moonbranch.mjs observe shop.branch.json examples/shop/probes.json > before.json
MOONBRANCH_TARGET=moonbranch_demo_candidate node bin/moonbranch.mjs observe shop.branch.json examples/shop/probes.json > after.json
node bin/moonbranch.mjs observation-diff examples/shop/recipe.json before.json after.json
```

探针支持行数、非空数、去重计数以及 PostgreSQL 类型允许的和、最小值、最大值。只对经过批准的测试字段执行；聚合中间报告可能包含业务分组值，差异报告只给计数。内部不接受用户提供的任意 SQL。回滚不撤销序列或数据库日志等非事务性副作用。

[端到端脚本](../scripts/integration.mjs)覆盖完整输入示例、命令组合和失败检查。向命令传入 `--help` 查看参数列表。
