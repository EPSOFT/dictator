#!/bin/bash
set -euo pipefail
python -c 'import yt_dlp, markdownify, pandas, PIL, docx, openpyxl'
ffmpeg -version >/dev/null
tesseract --list-langs | grep -qx rus
fd --version
yt-dlp --version
