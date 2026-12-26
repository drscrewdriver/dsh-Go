# Fork Notice / Fork 改版声明

## 原版与署名 / Original work and attribution

- **Original project / 原版项目**：DSH Go（[ccch1mneyyy/dsh-go](https://github.com/ccch1mneyyy/dsh-go)）
- **Original author / 原作者**：[ccch1mneyyy](https://github.com/ccch1mneyyy)
- **Upstream source / 原版来源**：https://github.com/ccch1mneyyy/dsh-go
- **Upstream base / 所基于上游版本**：v2.3.3（tag commit `da15c4d81b3c56b58c070838898fcb7a3df33d73`）
- **Upstream license / 原版许可**：AGPL-3.0（`sdk/` 与 `examples/` 为 MIT）；第三方声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。原版版权、作者署名与免责声明继续保留并适用。

## 本 Fork / This fork

- **Fork modified source / Fork 改版来源**：https://github.com/drscrewdriver/dsh-Go
- **Fork maintainer / Fork 维护者**：drscrewdriver（GitHub）
- **Relationship / 关系声明**：本仓库是基于上述原版仓库的修改版（fork），由 fork 维护者独立维护，**不是原作者 ccch1mneyyy 的官方发布，也不代表原作者认可或背书**。DSH Go 名称、标识与吉祥物的权利归属见 [ASSETS.md](ASSETS.md)；本 fork 不主张对其拥有权利。
- **License / 许可**：本 fork 的修改与原版一样按 AGPL-3.0 分发（`sdk/`、`examples/` 仍为 MIT）；详见 [LICENSE](LICENSE)。

## Fork 改造内容 / Fork modifications

相对于上游 v2.3.3，本 fork 主要增加了以下定制改造（并合入了上游 v2.3.3 的更新）：

- 移动端会话同步与传输接线：私有适配层路由、短列表缓存、游标/快照同步及重连回退。
- 会话删除能力回退：适配 `dsh-manage-session` 的安全删除面，两段确认与失败不假删。
- 宿主实例级任务看板与扩展面板读取：远程 carrier 无关的只读通道、独立游标。
- 同步中会话列表与快捷视图：缓存影子交互、活跃/待回复快捷筛选。
- 其他 fork 定制补丁；具体改动以本仓库源码、提交历史与本声明所列上游基线为准。

## 分发时的署名要求 / Attribution when redistributing

分发本 fork 或基于本 fork 的修改版时，请保留并显著展示：
1. 原作者 **ccch1mneyyy** 的署名与免责声明；
2. **原版来源** https://github.com/ccch1mneyyy/dsh-go 与本 fork 来源 https://github.com/drscrewdriver/dsh-Go；
3. 本 [FORK_NOTICE.md](FORK_NOTICE.md)、上游许可证（AGPL-3.0）及 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
