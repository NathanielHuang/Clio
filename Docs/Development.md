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

GitHub Actions在推送和提交合并请求时运行`./build.sh --check js`，覆盖Markdown渲染、写作模式和语法高亮。WebKit交互、PDF编辑及TeX编译仍在本机验证。

正式构建先验证签名，再整体替换项目根目录的Clio.app。若替换后签名检查失败，脚本会恢复旧版。

Sources目录使用Swift、AppKit、PDFKit和PDFium。Web目录使用CodeMirror、markdown-it和KaTeX，构建后由WKWebView离线加载。第三方来源和许可见Vendor/PDFium及应用资源中的Web/LICENSES.txt。

### Markdown写作

写作和源码共用同一个CodeMirror文稿和撤销历史。`Web/editor.js`负责切换视图、保存草稿和定位可见段落。`Web/styles.css`共用正文栏宽、字号和段落间距，`Web/markdown.js`为预览、表格单元格和折叠标题提供相同的行内渲染规则。

- `Web/writing.js`和`Web/writingRanges.js`处理可见范围内的格式、选择与输入法。`Web/writingFlow.js`按段落处理软换行和强制换行。
- `Web/writingFold.js`、`Web/writingMath.js`和`Web/writingTable.js`提供会影响块高度的装饰。光标移动和滚动不重建整页公式或表格。`Web/writingTableCore.js`生成保留原文格式的单元格修改。
- `Web/writingInspector.js`把公式和链接编辑面板放在文字排版区域外。草稿同步到原生文档的修改状态，完成时作为一次修改写入撤销历史。`Web/writingWidgets.js`负责正文内的对象。
- `Sources/WritingMode.swift`管理视图状态，`Sources/MarkdownOutline.swift`和`Web/writingOutline.js`同步大纲。`Sources/MarkdownAssets.swift`与`Sources/ExcerptDrag.swift`处理图片和摘录。
- `./build.sh --check js,memory,scrolling`覆盖语法、视图切换、真实WebKit块位置、表格保存和滚动。排查回归时可设环境变量`CLIO_DISABLE_WRITING=1`或偏好键`clioDisableWritingMode`临时关闭写作模式。

## 打包

正式版使用只读DMG。打包时在独立的Python环境中安装`dmgbuild==1.6.7`。

首次打包或清理`.build`后，打开[1.0.1安装包](https://github.com/NathanielHuang/Clio/releases/download/v1.0.1/Clio-1.0.1-macOS-arm64.dmg)，在仓库根目录执行`cp "/Volumes/Clio 1.0.1/.background.tiff" .build/Clio.tiff`，再推出安装盘。这个文件包含两种分辨率的背景。

```bash
python3 - <<'PY'
from pathlib import Path
import plistlib
from dmgbuild import build_dmg

app = Path("Clio.app").resolve()
version = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
image = Path(f"Releases/Clio-{version}-macOS-arm64.dmg")
image.parent.mkdir(exist_ok=True)
if image.exists():
    raise FileExistsError(image)
build_dmg(str(image.resolve()), f"Clio {version}", settings=dict(
    files=[str(app)], symlinks={"Applications": "/Applications"},
    icon=str(app / "Contents/Resources/ClioBook.icns"),
    background=str(Path(".build/Clio.tiff").resolve(strict=True)),
    window_rect=((256, 160), (768, 540)), icon_size=112, text_size=13,
    icon_locations={"Clio.app": (209, 365), "Applications": (559, 365)},
    grid_spacing=54, arrange_by=None, format="UDZO", compression_level=9,
    filesystem="HFS+", size="64M",
))
PY
```

发布前用`hdiutil verify`校验镜像。打开DMG，检查背景、图标位置和“应用程序”快捷方式。将应用复制到空目录，在该目录运行`codesign --verify --deep --strict Clio.app`。将DMG附到对应的GitHub Release，下载后与本地文件逐字节比对。
