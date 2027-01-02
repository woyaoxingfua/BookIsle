<div align="center">
  <img src="docs/screenshots/icon-light.png" width="88" alt="书屿应用图标">
  <h1>书屿 · BookIsle</h1>
  <p><em>于书海之中，留一座自己的岛。</em></p>
  <p>在 iPhone 上读自己的 TXT、EPUB 和 PDF。</p>
  <p>无需注册，离线阅读。书籍、进度和笔记都保存在本机。</p>
  <p><strong>iOS 17+</strong>　·　SwiftUI + UIKit　·　1.0.2 (41)</p>
  <p><a href="docs/GUIDE.md">图文指南</a>　·　<a href="https://github.com/woyaoxingfua/BookIsle/releases">下载 IPA</a>　·　<a href="#build">构建与安装</a>　·　<a href="docs/DEPENDENCIES.md">第三方组件</a></p>
</div>

| 封面墙 · 深色外观 | TXT · 章节阅读 | EPUB · 原书排版 |
| :---: | :---: | :---: |
| ![九本示例书组成的封面墙](docs/screenshots/shelf-night.png) | ![TXT 阅读页与底部工具栏](docs/screenshots/reader-txt.png) | ![EPUB 章节和正文](docs/screenshots/reader-epub.png) |

## 第一次打开

1. 在书架右上角点 **＋**，从「文件」选择一本或多本书。整批导入文件夹或 ZIP 时，打开旁边的 **⋯** 菜单。
2. 点封面开始阅读。轻点正文中间呼出工具栏，在「外观」调整字号、底色和翻页方式。
3. 选中文字做划线、写笔记。回到书架后，可以在底部「笔记」按关键词找回摘录。

换机或卸载前，到「设置 → 导出整库备份」保存一份副本。恢复备份会替换当前书库，建议先备份目标设备上的内容。

## 读连载，保留上次的位置

新版多了一章，书名从「整理 01_17 章」变成了「整理 01_18 章」，该怎么处理？

| 新版在哪里 | 操作 |
| --- | --- |
| 还在「文件」里 | 打开旧书的「⋯ → 书籍信息 → 用新版 TXT 更新」，选择包含前文的完整文件。核对后确认更新，可直接从新增部分读。 |
| 两版都已导入 | 打开「设置 → 导入与整理 → 扫描与合并」。检查保留版本和阅读进度，确认后旧版收进「已合并原件」。 |
| 拿到的只有新增章节 | 在「扫描与合并」里选「拼接分卷或章节」，按顺序排列各卷，生成新的 TXT。原书继续保留。 |

| 核对新版 | 找到同一部书 | 确认保留版本 |
| :---: | :---: | :---: |
| ![单本更新前的章节变化](docs/screenshots/txt-update.png) | ![扫描当前书架找到的续更](docs/screenshots/merge-scan.png) | ![合并时选择保留的版本](docs/screenshots/merge-review.png) |

程序会核对正文，并识别部分书头章数变化。书名或章节片段相似只能作为线索。**疑似副本不会互相复制进度、书签和划线。** 分享导入后，是否扫描、是否合并都由你决定。

## 三种格式，各有读法

| 格式 | 阅读时可以做什么 |
| --- | --- |
| **TXT** | 自动识别常见中文编码，按章节定位。可选仿真、覆盖、平移、上下滚动和无动画翻页，也可自定义分章与文本替换规则。 |
| **EPUB** | 沿用原书样式，或为可重排图书单独设置字体、行距和边距。排版偏好与 TXT 分开保存。 |
| **PDF** | 适应宽度、查看整页、按双栏顺序阅读，或通过缩略图跳页。带文字层的文档可以试用文本重排。 |

| 阅读外观 | PDF 排版 | 缩略图跳页 |
| :---: | :---: | :---: |
| ![翻页模式与点击热区](docs/screenshots/reader-appearance.png) | ![PDF 阅读模式选择](docs/screenshots/pdf-layout.png) | ![PDF 目录中的缩略图](docs/screenshots/pdf-thumbnails.png) |

## 整理与回顾

- **书架**　网格、封面墙、列表和极简布局可切换。按格式、状态或标签筛选，把同一系列加入合集。
- **封面**　内置 8 种样式和 12 套配色。程序生成的封面随系统外观切换，也可选择自己的图片。
- **搜索**　书架先查书名和作者，点「在全部书籍正文中搜索」后逐本查找。书内可直接查原文，支持边搜边看、停止和跳转。
- **笔记与统计**　集中查看划线和笔记，导出 Markdown。按月查看阅读时长、目标和阅读热力图。

| 列表多选 | 更换封面 | 书库空间 |
| :---: | :---: | :---: |
| ![选择多本书进行整理](docs/screenshots/shelf-list.png) | ![程序化封面编辑器](docs/screenshots/cover-editor.png) | ![原件、封面和数据库空间用量](docs/screenshots/storage.png) |

<details>
<summary>查看 8 种封面的日间与夜间效果</summary>

![八套生成封面，上两行为日间，下两行为夜间](docs/screenshots/cover-gallery.png)

</details>

## 数据与限制

- **检查更新**　在「设置与备份 → 关于」点「检查更新」，应用会访问 GitHub 查询最新正式版。没有后台轮询或自动安装，也不会发送书籍、笔记或进度。

- 应用没有在线书源或账号同步服务。请自行导入有权使用的图书。图片扫描版 PDF 可以按原页阅读，应用不提供 OCR。
- 整库迁移使用 `.lrbackup`。只带走一本书时，点书旁的「⋯ → 导出本书与阅读数据」。也可以多选后批量导出 `.lrbook`。[查看导出区别和恢复步骤](docs/GUIDE.md#backup)
- 图片均来自 iPhone 16 模拟器和项目内的示例数据。示例书不随正式版预装。

<a id="build"></a>
## 构建与安装

**安装发布版**　从 [Releases](https://github.com/woyaoxingfua/BookIsle/releases/latest) 下载同一版本的 IPA 和 `.sha256` 文件，先校验，再自行签名。以下命令适用于 macOS，在下载目录运行。

```bash
shasum -a 256 -c BookIsle-1.0.2-build41-unsigned.ipa.sha256
```

**从「本地阅读」升级**　先导出整库备份，保留原应用，沿用之前的签名身份与应用标识进行覆盖安装。书屿保留了原有的工程名 `LocalReader` 与默认 Bundle Identifier `com.localreader.ios`。

项目面向 iPhone，最低支持 iOS 17。开发与测试环境为 macOS、Xcode 16.1 和 iOS 18.1 模拟器。依赖随源码放在 [Vendor](Vendor)，请保留目录结构。

**用 Xcode 打开**　打开 [LocalReader.xcodeproj](LocalReader.xcodeproj)，选择 `LocalReader` 方案和 iPhone 模拟器，按 ⌘R。真机运行前，在 Signing & Capabilities 选择自己的 Team 和可用的 Bundle Identifier，并配置签名。

**用命令行构建**　在项目根目录运行以下命令。若本机没有默认模拟器，可通过 `DESTINATION` 选择已安装的设备与系统版本。

```bash
bash scripts/build_simulator.sh
ONLY_CORE=1 bash scripts/test.sh
```

运行完整 UI 测试请使用专用模拟器，测试会重置其中的应用数据。只有修改了 `project.yml` 或需要重新生成工程时才需要 XcodeGen。

```bash
bash scripts/test.sh
bash scripts/package_unsigned_ipa.sh
```

发布正式版时，请递增内部构建号，用公开版本号创建对应标签（如 `v1.0`），并保留脚本生成的 IPA 文件名。客户端从最新正式版的 IPA 文件名读取构建号。

打包输出为 `outputs/BookIsle-1.0.2-build41-unsigned.ipa` 和 SHA-256 校验文件。无签名 IPA 需要签名后才能安装到真机。

[使用指南](docs/GUIDE.md) · [第三方组件与许可证](docs/DEPENDENCIES.md)

## 许可

书屿的原创代码和文档采用 [MIT + NO CLAUDE（MITNC-1.0）](LICENSE)。许可条款排除了 Anthropic 及条款中定义的相关方。请在使用或分发前阅读完整条款。

[第三方组件](docs/DEPENDENCIES.md) 各自保留原许可证。

开发与评审请先阅读[工程规范](docs/ENGINEERING.md)。
