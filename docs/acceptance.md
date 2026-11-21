# MoonBranch 0.3.0 验收复现

公开入口：[GitHub](https://github.com/zlhahaha/MoonBranch) · [提交记录](https://github.com/zlhahaha/MoonBranch/commits/main/) · [GitHub Actions](https://github.com/zlhahaha/MoonBranch/actions/workflows/ci.yml) · [Mooncakes](https://mooncakes.io/docs/zlhahaha/moonbranch)。

| 验收项 | 可检查证据 |
| --- | --- |
| MoonBit 为主，moonc ≥ 0.10.14 | [MoonBit 模块](../moon.mod)、[CI 版本门槛](../.github/workflows/ci.yml)。实际本地编译器为 0.10.20；未声称所有 0.10.14 工具链都兼容。 |
| 公开仓库及提交历史 | 上述 GitHub 默认分支和提交链接。 |
| 核心实现 | [数据库内闭包](../indexed_capture.mbt)、[内存参考实现](../slice.mbt)、[恢复与预演](../restore.mbt)。Node 处理文件、摘要与进程。 |
| 目标、安装、使用文档 | [README](../README.md)、[配方协议](recipe.md)。 |
| CI 检查、构建和测试 | [CI](../.github/workflows/ci.yml)，验证 PostgreSQL 16、18。 |
| 可运行示例 | [合成订单、迁移和配方](../examples/shop)。 |
| 核心路径测试 | MoonBit 单测及 [PostgreSQL 端到端测试](../scripts/integration.mjs)。 |
| Mooncakes 发布 | 上述注册表入口。 |
| 许可及素材来源 | [Apache-2.0](../LICENSE)、[设计与来源](design.md)。夹具为自制合成数据，无外部数据集或移植代码。 |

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

行数门槛独立于测试数量。脚本排除空行、纯注释、独立多行字符串内容（包括 SQL 模板）、测试、生成文件、依赖和 Node 桥接。CI 在两个 PostgreSQL 版本的任务中都强制执行门槛。
