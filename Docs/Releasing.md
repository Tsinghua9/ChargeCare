# 准备 macOS 下载包

GitHub 自动生成的源码压缩包不含编译好的 App。供普通用户下载的是 **ChargeCare-universal.zip**，展开后仅有一个 `ChargeCare.app`。同名资产让不同版本的安装指引保持一致。

## 本地检查

在项目根目录运行 `./Scripts/release.sh`。使用与 [README](../README.md#从源码构建) 相同的工具链。脚本不会创建标签、上传文件或发布。它会重建当前版本，在解压目录用隔离只读模式检查首次刷新，然后关闭自己的测试进程。若同路径的应用正在运行，构建脚本会停止。

| 当前版本目录 `dist/0.3.3/` | 用途 |
| --- | --- |
| `ChargeCare-universal.zip` | 下载附件，包含 arm64 和 x86_64 |
| `ChargeCare-universal.zip.sha256` | 校验附件，与 ZIP 放在同一目录即可验证 |
| `Release.md` | 可粘贴到发布页的说明，含本次 ZIP 的 SHA-256 |
| `ChargeCare-source.zip` 及校验文件 | 本地源码归档。GitHub 会另外提供标签对应的源码 |

发布前需从将要打标签的源码重新生成文件，检查工作区和版本号是否与候选构建一致。构建脚本在签名前对待打包的可执行文件去除调试信息，并检查其中是否仍含本地用户目录路径。确认未夹带用户数据、日志或额外程序，核对[验证记录](Verification.md)。重新签名或打包后要重新计算校验值，并同步更新发布说明。

## 对外发布

1. 当前脚本采用 ad-hoc 临时签名。面向体验用户时建议标为 **Pre-release**，明确下载后 macOS 可能阻止打开。面向普通用户正式分发前，建议使用 Developer ID Application 签名、启用 Hardened Runtime、完成 [Apple 公证](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)并装订票据，然后在另一台 Mac 测试带下载隔离标记的分发包。上述签名、公证和外部测试不在本地脚本中。
2. 经维护者确认后，在与验证版本一致的提交上创建版本标签（本次拟用 `v0.3.3`）。按 [GitHub 发布指南](https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository)创建草稿，附上应用 ZIP 与对应校验文件，检查说明和预发布标记。不要上传整个 dist 目录。
3. 发布后用未登录浏览器确认资产可下载，核对校验值，复测解压和首次启动。预发布版应使用已核实的具体版本下载地址。稳定版可使用 GitHub 提供的[最新版本附件链接](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases)。README 在附件可用前只指向发布列表。
