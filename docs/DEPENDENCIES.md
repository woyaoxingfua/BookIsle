# 第三方组件

[返回项目首页](../README.md)

项目使用本地 Swift Package。构建时请保持 Vendor 下各目录的相对位置。项目工程直接引用 GRDB、Readium 和 ReadiumZIPFoundation，其他组件由这些包引入。

### EPUB 兼容改动

升级 Readium 时保留以下本地修改，并运行 `LocalReaderTests/EPUBTypographyTests` 和 `LocalReaderUITests/LocalReaderUITests/testEPUBPresetAndReturnToSharedSettings`。

- `OPFParser` 保留书脊全屏属性和正文字体声明。`EPUBNavigatorViewModel` 在提供阅读资源时传递页面信息，保留外部 CSS 中的多看出血与缩进声明。文件原件保持不变。
- `EPUBReflowableSpreadView` 根据当前文档的独立图页标记调整分页及滚动视口。正文视口在安全区内额外预留已启用的页眉和页脚，避免文字在滚动时穿过状态行。`refreshReadingInsets` 负责更新已加载的页面。`setIllustrationPage(_:)` 与 `EPUBNavigatorViewController.updateStandaloneArtwork(_:for:)` 接收异步背景图接管通知，确保解码晚到时仍更新对应页面视口与页眉页脚状态。应用根据可见资源的 progression 区间计算本节屏数。`EPUBNavigatorViewController` 只向阅读界面报告可见页，避免预加载相邻图页时隐藏正文的页眉。
- 应用层 `EPUBReaderScript` 从 App 包的 `EPUBWebScripts/` 加载离线脚本。资源目录整体复制，保持原名与目录结构。`StyleEngine.js` 负责运行期原地热更新与撤销正文/覆盖字体/纯净排版样式（仅新增未声明自定义字体时重建 Navigator）。固定版 EPUB 不注入重排样式。详见[工程规范](ENGINEERING.md)。
- 横排与竖排（cjk-vertical）Readium CSS 均在日间主题保留标记过的标题及图注配色（`data-lr-ink`），夜间继续使用阅读主题。外部样式尚未就绪时，应用脚本在 load 时处理字体和出血。普通正文中的注号图片不再阻止套用正文样式。
- 导航器公开当前视图就绪及末尾状态，区分翻页请求被拒与真正翻到末页。进度条用 Readium 的资源位置计算章节边界，只在预览时估算文件内部小节，跳转保留原始定位信息。

实现参考[历史扩展说明](https://dongzl.github.io/2020/08/01/32-Duokan-Epub-Specification/index.html)和[多看 EPUB 制书笔记](https://blog.bowenzhu.com/novel-downloader/notes/duokan_epub/)。内置字体名使用系统可用字体近似映射。双页跨屏属性按单屏图处理。独立图页默认居中铺满，「看全图」模式保留图像四边。外部样式晚到时在 load 事件补查，纯背景图页加载成功后改用同源图片。弹注保留文字、分段、粗体与斜体，未内嵌原书任意 HTML。

| 组件 | 在项目中的用途 | 随源文件 |
| --- | --- | --- |
| GRDB.swift | SQLite 数据持久化与检索 | [许可证](../Vendor/GRDB.swift/LICENSE) |
| Readium | 解析电子出版物、导航与显示 EPUB | [许可证](../Vendor/Readium/LICENSE) |
| ReadiumZIPFoundation | ZIP 文件读写 | [许可证](../Vendor/ReadiumZIPFoundation/LICENSE) |
| CryptoSwift | Readium 依赖 | [许可证](../Vendor/CryptoSwift/LICENSE) |
| DifferenceKit | Readium 依赖 | [许可证](../Vendor/DifferenceKit/LICENSE) |
| Fuzi | Readium 依赖 | [许可证](../Vendor/Fuzi/LICENSE) |
| SwiftSoup | Readium 依赖 | [许可证](../Vendor/SwiftSoup/LICENSE) |
| Zip | Readium 依赖 | [许可证](../Vendor/Zip/LICENSE) |

Readium CSS 还附带 [AccessibleDfA 字体许可](../Vendor/Readium/Sources/Navigator/EPUB/Assets/Static/readium-css/fonts/LICENSE-AccessibleDfa) 和 [iA Writer Duospace 字体许可](../Vendor/Readium/Sources/Navigator/EPUB/Assets/Static/readium-css/fonts/LICENSE-IaWriterDuospace.md)。

以上许可对应各自组件。项目内的本地包清单以随附版本为准。

## EPUB 兼容问题的定位与回归

1. 先确定是原书资源、网页识别、偏好覆盖还是导航定位。记录页面结构、排版模式、主题与视口。用无版权内容的最小合成页面复现，同时准备一个外观相似但应保留原样的反例。
2. `PageAnalyzer.js` 识别可见结构、独立背景、混排内容图和展示文字，并集中提供脚注图片与正文图片查询原语。`DuokanCompat.js` 管多看私有扩展、出血缩进、脚注列表与画廊交互。`TypographyEnhance.js` 管通用 CJK 标题护色、主题底纹混合与逆序尾页空白裁剪。`MediaFixer.js` 管暗夜透明黑线图、图片纵横比与宽表格修复（批量先读后写）。`PageCoordinator.js` 负责外部样式表就绪等待、按序执行模块并统一 rAF 防抖调度。`Artwork.js` 在符合条件时接管独立图页。优先在识别层调整判断，避免在阅读菜单或主题代码中重做判断。
3. `EPUBProseStyle.layoutScript` 与 `runtimeApplyScript` 为每个可重排资源选择一种文字策略，`StyleEngine.js` 负责运行期原地切换与撤销。纯净模式优先，其次按预设选择正文样式或原书字体覆盖。无须覆盖时保留原样。`ReaderBridge.js` 负责简繁转换、脚注与图片交互。
4. 在仓库根目录执行 `python scripts/check_epub_layout.py`。需要已有 Python 3.10+、Playwright 与 WebKit。该脚本禁用网络，覆盖脚本层的主题、视口和页面结构组合。再在 Mac 执行 `LocalReaderTests/EPUBTypographyTests` 验证真实 Swift 注入、WKWebView 和 Readium。最终按工程规范跑完整回归。
5. 识别有边界。多图、可见图注、交互元素和复杂背景优先保留原布局。纯净模式按语义和实际尺寸区分内容与装饰，不能可靠还原所有 CSS 绘图。不要仅凭单本书的截图扩大覆盖范围。
