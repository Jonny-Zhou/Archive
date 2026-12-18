# Archive

封存仓：开发接近闭环、不再继续开发的项目历史归档。所有封存项目只存放在本仓，不再保留独立仓库。

## 命名对照

| 前缀 | 项目 | 分支与标签 |
|---|---|---|
| `LiveContainer_LC` | LiveContainer（Jonny 线，3.8.15.x，终版 3.8.15.33） | 主分支 `LiveContainer_LC`；子分支 `LiveContainer_LC-<原分支名>`（如 `LiveContainer_LC-publish-3.8.15.33`）；标签 `LiveContainer_LC/<原标签>` |
| `LiveContainer_vaeann` | LiveContainer（vaeann 线，终版 3.8.15.117） | 主分支 `LiveContainer_vaeann`；子分支 `LiveContainer_vaeann-lchome`、`LiveContainer_vaeann-lc-release`、`LiveContainer_vaeann-pages`；标签 `LiveContainer_vaeann/1.0`、`/archive-2026-12-15`、`/nightly` |
| `zContainer_ZC` | zContainer（2.0.0.x，终版 2.0.0.50） | 主分支 `zContainer_ZC`（原 zcontainer 分支）；子分支 `zContainer_ZC-main`、`zContainer_ZC-zc-release`、`zContainer_ZC-zc-intents`、`zContainer_ZC-icon-car-build`；标签 `zContainer_ZC/zc-1.1` |
| `translator-original-backup` | SideStore 汉化模块原版文件备份 | 分支 `translator-original-backup`：`SideStoreTranslator.dylib` + `zh-Hans.json`（原版原件，手动导入用） |

## 封存发布（release）

- `archive-lc-3.8.15.33`：LC 3.8.15.33 独立版 + 二合一安装包及软件源（apps_nightly.json / apps_ss_lc.json）
- `archive-zc-2.0.0.50`：ZC 2.0.0.50 安装包及软件源（apps.json）
- `archive-vaeann-3.8.15.117`：vaeann 线 .117 独立版 + 二合一安装包

## 恢复方法

封存仓已脱离 fork 网络，不能直接接回上游。恢复任一项目时：

1. 重新 fork 对应上游（LC → LiveContainer/LiveContainer；ZC → getzeusapp/LiveContainer）。
2. 把本仓对应封存分支合并进新 fork（`git fetch` 本仓分支后 merge，或 cherry-pick 需要的提交）。
3. 子分支与标签按上表对照关系一并取回。

## 说明

- 归档历史中原 `.github/workflows/` 目录改名为 `.github/workflows-archived/`（绕开推送令牌的 workflows 限制；文件内容完整保留，提交数不变，SHA 因此变化）。恢复后如需启用 CI，把目录名改回即可。
- 源 JSON 中的下载、图标、截图链接已指向本仓 release 与分支，封存源可继续使用。
