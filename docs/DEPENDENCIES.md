# 第三方组件

[返回项目首页](../README.md)

项目使用本地 Swift Package。构建时请保持 Vendor 下各目录的相对位置。项目工程直接引用 GRDB、Readium 和 ReadiumZIPFoundation，其他组件由这些包引入。

### EPUB 兼容改动

升级 Readium 时保留以下本地修改，并运行 `LocalReaderTests/EPUBTypographyTests` 和 `LocalReaderUITests/LocalReaderUITests/testEPUBPresetAndReturnToSharedSettings`。

- `OPFParser` 保留书脊全屏属性和正文字体声明。`EPUBNavigatorViewModel` 在提供阅读资源时传递页面信息，保留外部 CSS 中的多看出血与缩进声明。文件原件保持不变。
- `EPUBReflowableSpreadView` 根据当前文档的独立图页标记调整分页及滚动视口。正文视口在安全区内额外预留已启用的页眉和页脚，避免文字在滚动时穿过状态行。refreshReadingInsets 负责更新已加载的页面。应用根据可见资源的 progression 区间计算本节屏数。`EPUBNavigatorViewController` 只向阅读界面报告可见页，避免预加载相邻图页时隐藏正文的页眉。
- 应用层 `EPUBReaderScript` 处理中文排版、图页、画廊、弹注及交互图片。`EPUBProseStyle` 限定用户偏好覆盖范围。固定版 EPUB 不注入重排样式。
- 横排 Readium CSS 在日间主题保留标记过的标题及图注配色，夜间继续使用阅读主题。外部样式尚未就绪时，应用脚本在 load 时处理字体和出血。普通正文中的注号图片不再阻止套用正文样式。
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
