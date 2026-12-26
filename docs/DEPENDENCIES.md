# 第三方组件

[返回项目首页](../README.md)

项目使用本地 Swift Package。构建时请保持 Vendor 下各目录的相对位置。项目工程直接引用 GRDB、Readium 和 ReadiumZIPFoundation，其他组件由这些包引入。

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
