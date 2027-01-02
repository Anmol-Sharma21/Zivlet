#!/usr/bin/env python3
"""Writes Blank.docx, Blank.xlsx and Blank.pptx for New File into Extensions/FinderMenu/Templates.

The Word and Excel parts follow MacNewFile (GPL-3.0, see THIRD_PARTY_NOTICES.md); the PowerPoint parts are Zivlet's,
with the master, layout and theme the format requires. Output is the same bytes on every run.
Usage: Scripts/make-office-templates.py
"""
import zipfile
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "Extensions/FinderMenu/Templates"
HEAD = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
PKG = "http://schemas.openxmlformats.org/package/2006"
DOC = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
OFFICE = "application/vnd.openxmlformats-officedocument"
DRAWING = "http://schemas.openxmlformats.org/drawingml/2006/main"


def types(parts):
    rows = "".join(f'<Override PartName="{n}" ContentType="{OFFICE}.{t}+xml"/>' for n, t in parts)
    return (f'<Types xmlns="{PKG}/content-types"><Default Extension="rels" '
            'ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            f'<Default Extension="xml" ContentType="application/xml"/>{rows}</Types>')


def rels(*targets):
    rows = "".join(f'<Relationship Id="rId{i}" Type="{DOC}/{kind}" Target="{target}"/>'
                   for i, (kind, target) in enumerate(targets, 1))
    return f'<Relationships xmlns="{PKG}/relationships">{rows}</Relationships>'


def package(name, parts):
    with zipfile.ZipFile(OUT / name, "w", zipfile.ZIP_DEFLATED) as archive:
        for path, text in parts.items():
            info = zipfile.ZipInfo(path, (1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, HEAD + text)


def word():
    ns = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
    font = ('<w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Calibri"/>'
            '<w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr>')
    package("Blank.docx", {
        "[Content_Types].xml": types([("/word/document.xml", "wordprocessingml.document.main"),
                                      ("/word/styles.xml", "wordprocessingml.styles")]),
        "_rels/.rels": rels(("officeDocument", "word/document.xml")),
        "word/_rels/document.xml.rels": rels(("styles", "styles.xml")),
        "word/styles.xml": f'<w:styles {ns}><w:docDefaults><w:rPrDefault>{font}</w:rPrDefault></w:docDefaults>'
                           '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/>'
                           '</w:style></w:styles>',
        "word/document.xml": f'<w:document {ns}><w:body><w:p/></w:body></w:document>',
    })


def excel():
    main = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
    package("Blank.xlsx", {
        "[Content_Types].xml": types([("/xl/workbook.xml", "spreadsheetml.sheet.main"),
                                      ("/xl/worksheets/sheet1.xml", "spreadsheetml.worksheet"),
                                      ("/xl/styles.xml", "spreadsheetml.styles")]),
        "_rels/.rels": rels(("officeDocument", "xl/workbook.xml")),
        "xl/_rels/workbook.xml.rels": rels(("worksheet", "worksheets/sheet1.xml"), ("styles", "styles.xml")),
        "xl/workbook.xml": f'<workbook {main} xmlns:r="{DOC}"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/>'
                           '</sheets></workbook>',
        "xl/worksheets/sheet1.xml": f'<worksheet {main}><sheetData/></worksheet>',
        "xl/styles.xml": f'<styleSheet {main}><fonts count="1"><font><sz val="11"/><name val="Calibri"/>'
                         '<family val="2"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/>'
                         '</fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border>'
                         '<left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1">'
                         '<xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="1">'
                         '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs></styleSheet>',
    })


def theme():
    colours = {"accent1": "4472C4", "accent2": "ED7D31", "accent3": "A5A5A5", "accent4": "FFC000",
               "accent5": "5B9BD5", "accent6": "70AD47", "hlink": "0563C1", "folHlink": "954F72"}
    scheme = ('<a:dk1><a:srgbClr val="000000"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1>'
              '<a:dk2><a:srgbClr val="44546A"/></a:dk2><a:lt2><a:srgbClr val="E7E6E6"/></a:lt2>'
              + "".join(f'<a:{n}><a:srgbClr val="{v}"/></a:{n}>' for n, v in colours.items()))
    face = '<a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/>'
    fill = '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
    effect = "<a:effectStyle><a:effectLst/></a:effectStyle>"
    return (f'<a:theme xmlns:a="{DRAWING}" name="Blank"><a:themeElements><a:clrScheme name="Blank">{scheme}'
            f'</a:clrScheme><a:fontScheme name="Blank"><a:majorFont>{face}</a:majorFont><a:minorFont>{face}'
            f'</a:minorFont></a:fontScheme><a:fmtScheme name="Blank"><a:fillStyleLst>{fill * 3}</a:fillStyleLst>'
            f'<a:lnStyleLst>{f"<a:ln w=%s>{fill}</a:ln>".replace("%s", chr(34) + "6350" + chr(34)) * 3}</a:lnStyleLst>'
            f'<a:effectStyleLst>{effect * 3}</a:effectStyleLst><a:bgFillStyleLst>{fill * 3}</a:bgFillStyleLst>'
            '</a:fmtScheme></a:themeElements></a:theme>')


def powerpoint():
    ns = (f'xmlns:a="{DRAWING}" xmlns:r="{DOC}" '
          'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"')
    tree = ('<p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
            '<p:grpSpPr/></p:spTree>')
    follow = "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>"
    mapping = ('<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" '
               'accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" '
               'folHlink="folHlink"/>')
    background = '<p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg>'
    package("Blank.pptx", {
        "[Content_Types].xml": types([
            ("/ppt/presentation.xml", "presentationml.presentation.main"),
            ("/ppt/slides/slide1.xml", "presentationml.slide"),
            ("/ppt/slideLayouts/slideLayout1.xml", "presentationml.slideLayout"),
            ("/ppt/slideMasters/slideMaster1.xml", "presentationml.slideMaster"),
            ("/ppt/theme/theme1.xml", "theme")]),
        "_rels/.rels": rels(("officeDocument", "ppt/presentation.xml")),
        "ppt/_rels/presentation.xml.rels": rels(
            ("slideMaster", "slideMasters/slideMaster1.xml"), ("slide", "slides/slide1.xml"),
            ("theme", "theme/theme1.xml")),
        "ppt/presentation.xml": f'<p:presentation {ns}><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/>'
                                '</p:sldMasterIdLst><p:sldIdLst><p:sldId id="256" r:id="rId2"/></p:sldIdLst>'
                                '<p:sldSz cx="12192000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/>'
                                '</p:presentation>',
        "ppt/slides/_rels/slide1.xml.rels": rels(("slideLayout", "../slideLayouts/slideLayout1.xml")),
        "ppt/slides/slide1.xml": f'<p:sld {ns}><p:cSld>{tree}</p:cSld>{follow}</p:sld>',
        "ppt/slideLayouts/_rels/slideLayout1.xml.rels": rels(("slideMaster", "../slideMasters/slideMaster1.xml")),
        "ppt/slideLayouts/slideLayout1.xml": f'<p:sldLayout {ns} type="blank" preserve="1"><p:cSld name="Blank">{tree}'
                                             f'</p:cSld>{follow}</p:sldLayout>',
        "ppt/slideMasters/_rels/slideMaster1.xml.rels": rels(
            ("slideLayout", "../slideLayouts/slideLayout1.xml"), ("theme", "../theme/theme1.xml")),
        "ppt/slideMasters/slideMaster1.xml": f'<p:sldMaster {ns}><p:cSld>{background}{tree}</p:cSld>{mapping}'
                                             '<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/>'
                                             '</p:sldLayoutIdLst></p:sldMaster>',
        "ppt/theme/theme1.xml": theme(),
    })


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    for make in (word, excel, powerpoint):
        make()
