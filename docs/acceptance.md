# MoonBranch 0.3.1 验收复现

公开入口：[GitHub](https://github.com/zlhahaha/MoonBranch) · [提交记录](https://github.com/zlhahaha/MoonBranch/commits/main/) · [GitHub Actions](https://github.com/zlhahaha/MoonBranch/actions/workflows/ci.yml) · [Mooncakes](https://mooncakes.io/docs/zlhahaha/moonbranch)。

| 验收项 | 可检查证据 |
| --- | --- |
| MoonBit 为主，moonc ≥ 0.10.14 | [MoonBit 模块](../moon.mod)、[CI 版本门槛](../.github/workflows/ci.yml)。实际本地编译器为 0.10.20；未声称所有 0.10.14 工具链都兼容。 |
| 公开仓库及提交历史 | 上述 GitHub 默认分支和提交链接。 |
| 核心实现 | [数据库内闭包](../indexed_capture.mbt)、[内存参考实现](../slice.mbt)、[恢复与预演](../restore.mbt)。Node 处理文件、摘要与进程。 |
| 目标、安装、使用文档 | [README](../README.md)、[配方协议](recipe.md)。 |
| CI 检查、构建和测试 | [CI](../.github/workflows/ci.yml)，验证 PostgreSQL 16、18。 |
| 可运行示例 | [纯 MoonBit 离线样例](../examples/offline)、[合成订单、迁移和配方](../examples/shop)、[pgbench 交易重放](../examples/pgbench/replay.mjs)。 |
| 核心路径测试 | MoonBit 单测及 [PostgreSQL 端到端测试](../scripts/integration.mjs)。 |
| Mooncakes 发布 | 上述注册表入口。 |
| 许可及素材来源 | [Apache-2.0](../LICENSE)、[设计与来源](design.md)。订单夹具为项目自制，银行样本由 pgbench 生成。Umami 的迁移和站点夹具保留[上游 MIT 许可](../examples/umami/upstream/LICENSE)。 |

在配置好 `psql` 和隔离的 PostgreSQL 实例后，运行：

```sh
node scripts/measure-source.mjs --require-6000
moon fmt --check
moon check --deny-warn
moon test --deny-warn
moon build --target js --release --deny-warn cmd/main
node scripts/integration.mjs
```

最后一条命令需要账号能创建临时数据库。它会检查以下可见结果：

1. 同一订单的两条采集路径输出字节一致，且没有带出同一客户的其他订单。
2. 加入无关记录后，源表总计 **100,011 行**，默认路径仍只导出同样的 **4 行**；原扫描路径按设计拒绝超限数据。这个实验衡量导出范围，不代表执行计划一定不扫描源表，也不是通用性能承诺。
3. 对合法制品先预演再恢复：预演结束时目标表仍为空，正式恢复后可查到数据。对不兼容迁移，两种路径都返回约束错误并保持目标表为空。另有跨表延迟外键循环的独立用例。

默认采集将表名、主键和“允许向下扩展”作为递归状态。一行最多有两种状态，所以取到超过两倍预算的状态时，必然已超过行预算。输出仍通过独立的 MoonBit 内存实现验证与排序。PostgreSQL 递归去重语义见[官方文档](https://www.postgresql.org/docs/16/queries-with.html)。

行数门槛独立于测试数量。脚本排除空行、纯注释、独立多行字符串内容（包括 SQL 模板）、测试、示例、生成文件、依赖和 Node 桥接。CI 在两个 PostgreSQL 版本的任务中都强制执行门槛。

0.3.1 的统计为 **6,059 行有效 MoonBit 实现**。另有 206 行有效 MoonBit 测试、9 行离线示例和 3 行 Node 桥接声明，均单列。可在仓库根目录用上述第一条命令复算。

## 用上游交易核对裁剪结果

在相同环境中安装 `pgbench` 并运行 `node examples/pgbench/replay.mjs`。脚本调用它创建标准表、生成数据、添加外键并执行内置的 `tpcb-like` 交易。源库第一笔交易的历史记录给出账户和柜员主键。MoonBranch 据此采集账户、柜员及共同引用的网点，然后将这三行恢复到另一个空库。历史表由 pgbench 在交易执行时自行写入。[示例源码](../examples/pgbench/replay.mjs) · [PostgreSQL pgbench 文档](https://www.postgresql.org/docs/16/pgbench.html)

脚本以同一随机种子、单客户、单线程在两库重放该交易，断言账户、柜员、网点、金额和三个余额。PostgreSQL 18.6 本地实测中，种子 2026 对应金额 1,983，重放前的三个余额均为 1,983，重放后两库均为 3,966。这里验证一笔已选定交易的行为一致性。吞吐量、并发调度和其他交易需要各自的实验。

## 已复现的边界回归

Umami 案例使用固定版本的实际 PostgreSQL 迁移，分别验证访问分组、历史字段保留、约束失败和 DDL 回滚。复现命令为 `node examples/umami/replay.mjs`，两组 PostgreSQL CI 任务均执行该案例。[过程、输入和实测结果](../examples/umami/README.md)

MoonBit 测试还枚举了三行数据可形成的全部 64 种单外键图，逐一尝试 7 种非空根集合和启用、关闭子边的两种配置。在这 896 组输入中，测试通过沿父指针推导预期的祖先与后代集合，与库的实际输出逐行比较。这覆盖了共享父行、自引用、循环及空外键。[闭包测试](../graph_wbtest.mbt)

PostgreSQL 普通继承子表可以拥有独立主键。0.3.0 会把这样的子表列为可采集。回归用例在普通表上添加继承关系，检查父子两端都被标记，验证两种采集模式拒绝写出制品、预演和恢复保持目标为空。解除继承后，同一配方再次生成与原来字节一致的制品。[集成测试](../scripts/integration.mjs) · [PostgreSQL 继承目录](https://www.postgresql.org/docs/16/catalog-pg-inherits.html)
