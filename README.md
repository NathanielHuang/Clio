# Clio

Clio是一款轻量的macOS阅读与写作应用，支持PDF批注和编辑、Markdown所见即所得写作，以及TeX和Markdown的实时预览、双向定位与同步滚动。

可以把论文、源码和笔记并排打开，也可以将图表固定在浮窗中，翻页时随时对照。

[下载最新版](https://github.com/NathanielHuang/Clio/releases/latest) · [使用指南](GUIDE.md) · [本地开发](Docs/Development.md)

适用于搭载Apple Silicon的Mac，需macOS 15或更高版本。打开下载的DMG，将`Clio.app`拖入“应用程序”。

如需编译TeX，请另装TeX Live等环境，确保Clio能找到`latexmk`、所选引擎和用于双向定位的`synctex`。
