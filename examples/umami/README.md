# 用 Umami 的历史事件验证一次 PostgreSQL 迁移

Umami 是开源网站分析后端。它的 `05_add_visit_id` 迁移为每条历史页面事件补写访问 ID。开发者升级前要确认两件事：哪些页面仍属于同一次访问，以及哪些旧记录会让升级失败。这个案例在一个含 7 条事件的完整样本库中运行上游 SQL，再用 MoonBranch 分别提取 4 条和 1 条事件，复现两种结果。[Umami 项目](https://github.com/umami-software/umami) · [上游迁移原文](https://github.com/umami-software/umami/blob/60eaaaff60a38efb3c779a250742187ec9201944/db/postgresql/migrations/05_add_visit_id/migration.sql)

## 本地复现

从 MoonBranch 仓库根目录运行。需要 MoonBit、Node.js 22.4 或更高版本、`psql` 和可创建数据库的 PostgreSQL 测试账号。先配置 libpq 连接环境：`PGHOST`、`PGPORT`、`PGUSER` 和密码文件 `PGPASSFILE`。管理连接默认使用 `postgres` 库，也可以用 `PGDATABASE` 指定。下面三条命令在 Bash 和 PowerShell 中均可使用。

```sh
psql -X -w -d postgres -c "SELECT current_user, current_database()"
moon build --target js --release --deny-warn cmd/main
node examples/umami/replay.mjs
```

使用其他管理库时，将第一条命令中的 `postgres` 替换为对应库名。脚本为本次运行创建三个随机命名的临时库，结束时清理。迁移、夹具和许可已随仓库提供。脚本先校验上游文件的 SHA-256，断言全部通过后输出 JSON，命令成功退出。[运行脚本](replay.mjs) · [上游版本与校验值](upstream-lock.json)

## 验证过程

1. **建出真实的旧版表结构。** 在三个库中依次执行 Umami 原始迁移 01 至 04。固定取自 `v2.19.0` 的提交 `60eaaaff60a38efb3c779a250742187ec9201944`。04 和 05 是该提交里的迁移序号。站点名称与域名取自上游 Cypress 夹具，页面路径、会话、时间和事件 UUID 是本案例构造的测试输入。[上游文件](upstream/) · [事件数据](seed.sql)
2. **冻结两份升级前的数据。** 完整库有两个站点、三个会话和七条事件。用 `catalog`、`recipe` 和 `select-roots` 按目标站点选中四条记录，再按 `created_at IS NULL` 选中一条。迁移 05 只读写 `website_event`，所以配方只选这张表的十二个历史字段。每份制品经过 `capture` 和 `verify`，在独立的 04 库上先 `rehearse` 并检查表仍为空，再 `restore` 并逐列对照输入。[采集与恢复实现](replay.mjs)
3. **运行上游迁移并检查失败现场。** 用 `psql --single-transaction` 在完整库及单条异常事件库上执行原始 05 SQL。旧表允许显式写入空时间。回填时，这条事件无法通过按小时的等值连接匹配分组，`visit_id` 保持空值，随后设置 `NOT NULL` 触发 `23502`。脚本检查两库的原始事件逐列不变，新增列和两个索引均不存在。[迁移 SQL](upstream/db/postgresql/migrations/05_add_visit_id/migration.sql)
4. **重试并对照访问分组。** 将完整库及单行库中那一条合成事件的时间补为预设的 UTC 时间，重新执行同一份 05。四条正常事件的分支直接执行 05。三个库分别检查旧字段、非空约束和两个有效索引。由于上游会生成随机 UUID，对照的是每个访问 ID 包含哪些页面。这个判断能发现同一会话跨整点被错误合并，也能发现不同时段或不同会话的页面被放进错误分组。

## 实测结果

本地使用 PostgreSQL 18.6、UTC、Node.js 24.20.0 和 moonc 0.10.20，连续两次运行得到相同的两份制品摘要。下面的“完整库”均指七条事件的样本库。[本地 JSON 输出](result.pg18.json)

| 检查对象 | 观测结果 |
| --- | --- |
| 完整库、单条异常事件分支 | 首次迁移都返回 `23502`，两次事务均回滚。单条分支足以重现故障。 |
| 四条正常事件分支、修正后的完整库 | 同一站点均产生三组访问：同会话的 `/landing` 与 `/pricing` 同组，整点的 `/signup` 单列，同小时另一会话的 `/help` 单列。 |
| 修正后的完整库与单条分支，以及正常分支 | 迁移完成，所有事件都有 `visit_id`，该列为 `NOT NULL`，两个新索引有效，原字段逐列一致。 |

四条正常事件足以检验指定站点的访问语义。另一个站点的空时间行说明，只采集正常业务路径会遗漏能阻断整库升级的记录。这里的空时间是有意构造的历史边界值。实验范围为 Umami 的 PostgreSQL 迁移 SQL，未启动 Web 服务或 Prisma 迁移器。事务边界由案例脚本显式设置。本案例由 MoonBranch 项目执行。

Umami 的五份原始 SQL、Cypress 站点夹具及其许可位于 `upstream/`，遵循 MIT。案例脚本和自编测试数据遵循 MoonBranch 的 Apache-2.0。[上游许可证](upstream/LICENSE) · [MoonBranch 许可证](../../LICENSE)
