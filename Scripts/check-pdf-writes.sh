#!/usr/bin/env bash
# Every PDF that PDFKit or Quartz writes is rewritten and checked by qpdf. Refuses, in App, Worker
# and the package's Sources: `PDFDocument.write(` anywhere; `.write(to:`, `.write(toFile:` and `.dataRepresentation(` in
# a file that imports PDFKit or Quartz, which hands PDFKit on; and a Quartz PDF context (`closePDF(`, `mediaBox:`,
# `CGPDFContext`). Comment lines are skipped. ALLOWED names the files whose output reaches qpdf.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCES=()
for dir in "$REPO_ROOT/App" "$REPO_ROOT/Worker" "$REPO_ROOT/Packages/ZivletKit/Sources"; do
    [[ -d "$dir" ]] && SOURCES+=("$dir")
done
# ImagePDFWriter: the worker's PDFRewritingEngine rewrites its output; the in-process path has no qpdf.
# QuartzCompressor: PDFEngine+Compress passes each file it writes to PDFRewrite or zv_pdf_write_like.
ALLOWED=" Packages/ZivletKit/Sources/EngineImage/ImagePDFWriter.swift"
ALLOWED+=" Packages/ZivletKit/Sources/EnginePDF/QuartzCompressor.swift "
status=0

while IFS= read -r file; do
    relative=${file#"$REPO_ROOT"/}
    [[ "$ALLOWED" == *" $relative "* ]] && continue
    code=$(grep -vE '^[[:space:]]*//' "$file" || true)
    found=$(grep -E 'PDFDocument\.write\(|closePDF\(|mediaBox:|CGPDFContext' <<<"$code" || true)
    if grep -qE '^import (PDFKit|Quartz)' <<<"$code"; then
        found+=$(grep -E '\.write\((to|toFile):|\.dataRepresentation\(' <<<"$code" || true)
    fi
    if [[ -n "$found" ]]; then
        printf '%s:\n%s\n' "$relative" "$found" >&2
        status=1
    fi
done < <(find "${SOURCES[@]}" -name '*.swift')

if ((status != 0)); then
    echo "error: a PDF written by PDFKit or Quartz must be rewritten by qpdf; call PDFRewrite and name the" \
        "file in ALLOWED" >&2
fi
exit $status
