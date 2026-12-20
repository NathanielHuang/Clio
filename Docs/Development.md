# 本地开发

面向Apple Silicon和macOS15或更高版本。构建需要Apple命令行开发工具、Node.js、npm和Python3。编译TeX示例和运行集成检查使用`/Library/TeX/texbin`。使用已构建的应用无需Node.js。

在仓库根目录运行`./build.sh --release`即可生成`Clio.app`。源码已经附带三个示例文稿和Apple Silicon版PDFium。

日常修改只跑相关分组，例如`./build.sh --check editing,reading`。图形测试使用独立的后台窗口。

| 分组 | 检查内容 |
| --- | --- |
| `library`、`folders`、`drops` | 首页、文件夹预览、拖放 |
| `workspace`、`memory` | 分栏、弹窗、页面操作、选区、配色、离线字体、工作空间恢复 |
| `editing`、`reading`、`files` | PDF编辑、定位、固定选区、外部刷新、保存冲突 |
| `js`、`tex`、`scrolling` | 语法高亮、增量预览、三种TeX引擎、打包、双向滚动 |
| `performance`、`fullscreen` | 长笔记预览、TeX编译和补全、PDF图形撤销与重做、窗口铺满和还原 |

预览用`./build.sh --preview`。日常回归用`./build.sh --test`。发布前按顺序运行以下命令。

```bash
python3 Tests/Build.py
CLIO_OPTIMIZED_CHECKS=1 ./build.sh --test
./build.sh --check js,tex
CLIO_OPTIMIZED_CHECKS=1 ./build.sh --check performance,fullscreen
./build.sh --release
```

测试会自动读取本机TeX Live中可用的amsmath、geometry和hyperref手册。也可用环境变量CLIO_QA_PDFS逐行传入其他PDF的绝对路径，检查首页、中页、末页渲染和对象读取。

首次构建根据`package-lock.json`安装依赖。预览版和测试版使用独立的应用标识，存放在`.build`中。日常测试、优化测试和发布版分别缓存Swift可执行文件。切换模式时按源码内容、文件列表、编译选项和工具链检查缓存。`Tests/Build.py`检查保留旧时间戳的源码替换。必要时用`CLIO_FORCE_REBUILD=1`强制重新编译Swift。

正式构建先验证签名，再整体替换项目根目录的Clio.app。若替换后签名检查失败，脚本会恢复旧版。构建使用本机临时签名，未做Apple公证。

Sources目录使用Swift、AppKit、PDFKit和PDFium。Web目录使用CodeMirror、markdown-it和KaTeX，构建后由WKWebView离线加载。第三方来源和许可见Vendor/PDFium及应用资源中的Web/LICENSES.txt。

## 打包

先在`Resources/Info.plist`更新显示版本和递增的构建号。通过上述检查并构建后，按应用内的版本号生成压缩包和校验文件。使用Python的zipfile标记中文文件名的UTF-8编码。

```bash
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Clio.app/Contents/Info.plist)
archive="Clio-$version-macOS-arm64.zip"
mkdir -p Releases
python3 -m zipfile -c "Releases/$archive" Clio.app
(cd Releases && shasum -a 256 "$archive" > "$archive.sha256")
```

发布前将压缩包解压到空目录，对其中的应用运行`codesign --verify --deep --strict Clio.app`。将压缩包和校验文件附到对应的GitHub Release，仓库只跟踪源码、文档及构建所需的资源。
