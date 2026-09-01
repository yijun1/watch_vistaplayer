# VistaPlayer — Apple Watch 版 App Store 上架材料

50 个 App Store Connect 语言（locale shortcode 与官方一致）的完整上架材料：商店文案 + 营销截图。

## 目录结构

```
marketing-watch/
├── data/<locale>.json        # 50 份文案源数据（locale shortcode 命名，修改文案请改这里）
├── locales.py                # locale shortcode → 语言名文件夹映射
├── generate.py               # 截图生成：6 张 × 50 语言，422×514 PNG
├── build_store.py            # 导出 txt + 校验字符数限制
└── store/<语言名>/           # 最终产物（如 "English (U.S.)"、"Chinese (Simplified)"）
    ├── name.txt              # Name（≤30）
    ├── subtitle.txt          # Subtitle（≤30）
    ├── promotional_text.txt  # Promotional Text（≤170，可免审更新）
    ├── description.txt       # Description（≤4000）
    ├── keywords.txt          # Keywords（≤100，逗号分隔无空格）
    ├── copyright.txt         # Copyright
    ├── screenshots/01..06.png  # 营销截图 422×514（hero/transfer/formats/lyrics/queue/offline）
    └── privacy_policy.md + support.md   # 仅 Chinese (Simplified) 与 English (U.S.) 提供
```

## 语言

`store/` 文件夹名为完整语言名（`data/` 源文件名为对应的 App Store Connect locale shortcode）：
`English (U.S.) · Arabic · Bangla · Catalan · Chinese (Simplified) · Chinese (Traditional) · Croatian · Czech · Danish · Dutch · English (Australia) · English (Canada) · English (U.K.) · Finnish · French · French (Canada) · German · Greek · Gujarati · Hebrew · Hindi · Hungarian · Indonesian · Italian · Japanese · Kannada · Korean · Malay · Malayalam · Marathi · Norwegian · Odia · Polish · Portuguese (Brazil) · Portuguese (Portugal) · Punjabi · Romanian · Russian · Slovak · Slovenian · Spanish (Mexico) · Spanish (Spain) · Swedish · Tamil · Telugu · Thai · Turkish · Ukrainian · Urdu · Vietnamese`

## 重新生成

```bash
# 复用 iOS 营销目录的 venv（含 Pillow，raqm 已启用，支持阿拉伯语整形/RTL）
V=../code/VistaPlayer/marketing/.venv/bin/python

$V build_store.py        # 校验字符数并导出 txt（有超限会非零退出并列出）
$V generate.py           # 全量 300 张截图
$V generate.py ja ko     # 只重生成指定语言
```

## 注意事项

- 截图内手表界面为纯图形 mockup（无文字），仅 kicker/标题随语言变化；各文字体系使用对应系统字体（拉丁 Avenir Next、简体 Hiragino Sans GB、日韩 Hiragino/AppleSDGothicNeo、印度文 Kohinoor/MN 系列、阿拉伯/希伯来/繁中 Arial Unicode）。
- 阿拉伯语、希伯来语、乌尔都语为 RTL，依赖 Pillow 的 raqm 做文字整形。
- kicker 中的 "→" 在渲染时替换为 "»"（多款字体缺 "→" 字形）；JSON 源数据保持原文。
- Name 恒为 "VistaPlayer"（品牌词不翻译），Copyright 恒为 "© 2026 VistaPlayer"。
- 隐私政策与支持文档（`privacy_policy.md` / `support.md`）为 Markdown，托管时需转为网页（参考 iOS 端 `code/VistaPlayer/marketing/site/` 的 HTML 做法），并把实际 URL 填入 App Store Connect。
