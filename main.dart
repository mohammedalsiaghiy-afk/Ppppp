import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

// ---- convert.dart ----
class ConvertPage extends StatelessWidget {
  const ConvertPage({super.key});

  Future<void> run(BuildContext c, String k) async {
    final ext = {
      'img2pdf': ['jpg', 'jpeg', 'png', 'webp'],
      'txt2pdf': ['txt'],
      'txt2docx': ['txt'],
      'csv2xlsx': ['csv'],
      'docx2pdf': ['docx'],
      'docx2txt': ['docx'],
      'pdf2txt': ['pdf'],
    }[k]!;
    final ps = await pickFiles(ext, multi: k == 'img2pdf');
    if (ps.isEmpty || !c.mounted) return;
    try {
      final p = ps.first;
      final base = DateTime.now().millisecondsSinceEpoch.toString();
      File out;
      switch (k) {
        case 'img2pdf':
          out = await saveBytes('images_$base.pdf', await imagesToPdf(ps));
          break;
        case 'txt2pdf':
          out = await saveBytes('text_$base.pdf', await textToPdf('', await File(p).readAsString()));
          break;
        case 'txt2docx':
          out = await saveBytes('text_$base.docx', buildDocx(await File(p).readAsString()));
          break;
        case 'csv2xlsx':
          out = await saveBytes('table_$base.xlsx', Sheet.fromCsv(await File(p).readAsString()).toXlsx());
          break;
        case 'docx2pdf':
          out = await saveBytes('word_$base.pdf', await textToPdf('', docxText(await File(p).readAsBytes())));
          break;
        case 'docx2txt':
          out = await saveBytes('word_$base.txt', utf8.encode(docxText(await File(p).readAsBytes())));
          break;
        default:
          out = await saveBytes('pdf_$base.txt', utf8.encode(await pdfText(p)));
      }
      if (!c.mounted) return;
      toast(c, tr(c, 'saved'));
      if (out.path.endsWith('.pdf')) {
        Navigator.push(c, MaterialPageRoute(builder: (_) => PdfViewerPage(out.path)));
      } else {
        await shareFile(out.path);
      }
    } catch (e) {
      if (c.mounted) toast(c, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    const keys = ['img2pdf', 'txt2pdf', 'txt2docx', 'csv2xlsx', 'docx2pdf', 'docx2txt', 'pdf2txt'];
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'convert'))),
      body: ListView(children: [
        for (final k in keys)
          ListTile(
              leading: const Icon(Icons.swap_horiz),
              title: Text(tr(context, k)),
              onTap: () => run(context, k)),
      ]),
    );
  }
}

// ---- files.dart ----
class FilesPage extends StatefulWidget {
  const FilesPage({super.key});
  @override
  State<FilesPage> createState() => _FilesState();
}

class _FilesState extends State<FilesPage> {
  List<FileSystemEntity> items = [];

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final d = await appDir();
    final l = d.listSync().whereType<File>().toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    if (mounted) setState(() => items = l);
  }

  void open(File f) {
    final n = f.path.toLowerCase();
    Widget? page;
    if (n.endsWith('.pdf')) {
      page = PdfViewerPage(f.path);
    } else if (n.endsWith('.txt')) {
      page = WriterPage(initial: f.readAsStringSync(), name: f.path.split('/').last.replaceAll('.txt', ''));
    } else if (n.endsWith('.csv')) {
      page = SheetsPage(initial: Sheet.fromCsv(f.readAsStringSync()));
    }
    if (page == null) {
      shareFile(f.path);
    } else {
      Navigator.push(context, MaterialPageRoute(builder: (_) => page!)).then((_) => load());
    }
  }

  IconData icon(String n) {
    n = n.toLowerCase();
    if (n.endsWith('.pdf')) return Icons.picture_as_pdf;
    if (n.endsWith('.docx') || n.endsWith('.txt')) return Icons.description;
    if (n.endsWith('.xlsx') || n.endsWith('.csv')) return Icons.table_chart;
    return Icons.insert_drive_file;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'files'))),
      body: items.isEmpty
          ? Center(child: Text(tr(context, 'empty')))
          : ListView(children: [
              for (final f in items.cast<File>())
                ListTile(
                  leading: Icon(icon(f.path)),
                  title: Text(f.path.split('/').last, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => open(f),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(icon: const Icon(Icons.share), onPressed: () => shareFile(f.path)),
                    IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          await f.delete();
                          load();
                        }),
                  ]),
                ),
            ]),
    );
  }
}

// ---- formats.dart ----
bool hasArabic(String s) => RegExp(r'[\u0600-\u06FF]').hasMatch(s);

String xmlEsc(String s) =>
    s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

List<int> zipFiles(Map<String, String> files) {
  final ar = Archive();
  files.forEach((n, c) {
    final b = utf8.encode(c);
    ar.addFile(ArchiveFile(n, b.length, b));
  });
  return ZipEncoder().encode(ar)!;
}

const xmlHead = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
const relNs = 'http://schemas.openxmlformats.org/package/2006/relationships';
const docRel =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument';

List<int> buildDocx(String text) {
  final rtl = hasArabic(text);
  final paras = text.split('\n').map((l) =>
      '<w:p><w:pPr>${rtl ? '<w:bidi/>' : ''}</w:pPr><w:r>${rtl ? '<w:rPr><w:rtl/></w:rPr>' : ''}<w:t xml:space="preserve">${xmlEsc(l)}</w:t></w:r></w:p>').join();
  return zipFiles({
    '[Content_Types].xml':
        '$xmlHead<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
    '_rels/.rels':
        '$xmlHead<Relationships xmlns="$relNs"><Relationship Id="rId1" Type="$docRel" Target="word/document.xml"/></Relationships>',
    'word/document.xml':
        '$xmlHead<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>$paras</w:body></w:document>',
  });
}

String docxText(List<int> bytes) {
  final f = ZipDecoder().decodeBytes(bytes).findFile('word/document.xml');
  if (f == null) return '';
  final x = utf8.decode(f.content as List<int>);
  return x
      .replaceAll('</w:p>', '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
}

// ---- pdf_tools.dart ----
Future<pw.Font?> arabicFont() async {
  try {
    return await PdfGoogleFonts.notoNaskhArabicRegular();
  } catch (_) {
    return null;
  }
}

Future<Uint8List> textToPdf(String title, String text) async {
  final f = await arabicFont();
  final rtl = hasArabic(title + text);
  final doc = pw.Document();
  doc.addPage(pw.MultiPage(
    textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
    theme: f == null ? null : pw.ThemeData.withFont(base: f, bold: f),
    build: (c) => [
      if (title.isNotEmpty)
        pw.Header(level: 0, child: pw.Text(title, style: const pw.TextStyle(fontSize: 22))),
      ...text.split('\n').map((l) => pw.Paragraph(text: l.isEmpty ? ' ' : l)),
    ],
  ));
  return doc.save();
}

Future<Uint8List> imagesToPdf(List<String> paths) async {
  final doc = pw.Document();
  for (final p in paths) {
    final img = pw.MemoryImage(await File(p).readAsBytes());
    doc.addPage(pw.Page(
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.Center(child: pw.Image(img, fit: pw.BoxFit.contain))));
  }
  return doc.save();
}

Future<Uint8List> _finish(sf.PdfDocument d) async {
  final b = Uint8List.fromList(await d.save());
  d.dispose();
  return b;
}

Future<Uint8List> mergePdfs(List<String> paths) async {
  final out = sf.PdfDocument();
  out.pageSettings.margins.all = 0;
  for (final p in paths) {
    final src = sf.PdfDocument(inputBytes: await File(p).readAsBytes());
    for (var i = 0; i < src.pages.count; i++) {
      final page = src.pages[i];
      out.pageSettings.size = page.size;
      out.pages.add().graphics.drawPdfTemplate(page.createTemplate(), Offset.zero);
    }
    src.dispose();
  }
  return _finish(out);
}

Future<Uint8List> extractPages(String path, int from, int to) async {
  final src = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
  final out = sf.PdfDocument();
  out.pageSettings.margins.all = 0;
  final end = math.min(to, src.pages.count);
  for (var i = math.max(from, 1) - 1; i < end; i++) {
    final page = src.pages[i];
    out.pageSettings.size = page.size;
    out.pages.add().graphics.drawPdfTemplate(page.createTemplate(), Offset.zero);
  }
  src.dispose();
  return _finish(out);
}

Future<Uint8List> lockPdf(String path, String password) async {
  final d = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
  d.security.userPassword = password;
  d.security.algorithm = sf.PdfEncryptionAlgorithm.aesx256Bit;
  return _finish(d);
}

Future<Uint8List> compressPdf(String path) async {
  final d = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
  d.fileStructure.incrementalUpdate = false;
  d.compressionLevel = sf.PdfCompressionLevel.best;
  return _finish(d);
}

Future<Uint8List> watermarkPdf(String path, String text) async {
  final d = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
  final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 48);
  for (var i = 0; i < d.pages.count; i++) {
    final p = d.pages[i];
    final g = p.graphics;
    final sz = p.getClientSize();
    g.save();
    g.setTransparency(0.25);
    g.translateTransform(sz.width / 2, sz.height / 2);
    g.rotateTransform(-40);
    g.drawString(text, font,
        brush: sf.PdfBrushes.gray,
        bounds: const Rect.fromLTWH(-200, -30, 400, 60),
        format: sf.PdfStringFormat(
            alignment: sf.PdfTextAlignment.center,
            lineAlignment: sf.PdfVerticalAlignment.middle));
    g.restore();
  }
  return _finish(d);
}

Future<String> pdfText(String path) async {
  final d = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
  final t = sf.PdfTextExtractor(d).extractText();
  d.dispose();
  return t;
}

class PdfViewerPage extends StatelessWidget {
  final String path;
  const PdfViewerPage(this.path, {super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(path.split('/').last, style: const TextStyle(fontSize: 14))),
        body: PdfPreview(
          build: (_) => File(path).readAsBytes(),
          canChangeOrientation: false,
          canChangePageFormat: false,
          canDebug: false,
        ),
      );
}

class PdfToolsPage extends StatelessWidget {
  const PdfToolsPage({super.key});

  Future<void> run(BuildContext c, String tool) async {
    final ps = await pickFiles(['pdf'], multi: tool == 'merge');
    if (ps.isEmpty || !c.mounted) return;
    Uint8List out;
    try {
      switch (tool) {
        case 'view':
          Navigator.push(c, MaterialPageRoute(builder: (_) => PdfViewerPage(ps.first)));
          return;
        case 'merge':
          out = await mergePdfs(ps);
          break;
        case 'split':
          final r = await askText(c, tr(c, 'range_hint'));
          if (r == null || r.trim().isEmpty) return;
          final parts = r.split('-').map((e) => int.parse(e.trim())).toList();
          out = await extractPages(ps.first, parts.first, parts.last);
          break;
        case 'lock':
          final pw1 = await askText(c, tr(c, 'password'), obscure: true);
          if (pw1 == null || pw1.isEmpty) return;
          out = await lockPdf(ps.first, pw1);
          break;
        case 'watermark':
          final t = await askText(c, tr(c, 'wm_text'));
          if (t == null || t.isEmpty) return;
          out = await watermarkPdf(ps.first, t);
          break;
        default:
          out = await compressPdf(ps.first);
      }
      final f = await saveBytes('${tool}_${stamp()}.pdf', out);
      if (!c.mounted) return;
      toast(c, tr(c, 'saved'));
      Navigator.push(c, MaterialPageRoute(builder: (_) => PdfViewerPage(f.path)));
    } catch (e) {
      if (c.mounted) toast(c, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tools = {
      'view': Icons.picture_as_pdf,
      'merge': Icons.merge_type,
      'split': Icons.content_cut,
      'lock': Icons.lock,
      'watermark': Icons.water_drop,
      'compress': Icons.compress,
    };
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'pdf'))),
      body: ListView(
        children: tools.entries
            .map((e) => ListTile(
                leading: Icon(e.value),
                title: Text(tr(context, e.key)),
                onTap: () => run(context, e.key)))
            .toList(),
      ),
    );
  }
}

// ---- scan.dart ----
class ScanPage extends StatefulWidget {
  final bool ocr;
  const ScanPage({super.key, this.ocr = false});
  @override
  State<ScanPage> createState() => _ScanState();
}

class _ScanState extends State<ScanPage> {
  List<String> imgs = [];
  String text = '';
  bool busy = false;

  Future<void> scan() async {
    final sc = DocumentScanner(
        options: DocumentScannerOptions(
            documentFormat: DocumentFormat.jpeg,
            mode: ScannerMode.full,
            pageLimit: 50,
            isGalleryImport: true));
    try {
      final r = await sc.scanDocument();
      setState(() => imgs = [...imgs, ...(r.images ?? <String>[])]);
      if (widget.ocr && imgs.isNotEmpty) await runOcr();
    } catch (e) {
      if (mounted) toast(context, '$e');
    } finally {
      sc.close();
    }
  }

  Future<void> fromGallery() async {
    final r = await FilePicker.platform.pickFiles(type: FileType.image, allowMultiple: true);
    if (r == null) return;
    setState(() => imgs = [...imgs, ...r.paths.whereType<String>()]);
    if (widget.ocr) await runOcr();
  }

  Future<void> runOcr() async {
    setState(() => busy = true);
    final rec = TextRecognizer(script: TextRecognitionScript.latin);
    final b = StringBuffer();
    try {
      for (final p in imgs) {
        final r = await rec.processImage(InputImage.fromFilePath(p));
        b.writeln(r.text);
        b.writeln();
      }
    } catch (e) {
      if (mounted) toast(context, '$e');
    } finally {
      rec.close();
    }
    setState(() {
      text = b.toString().trim();
      busy = false;
    });
  }

  Future<File> makePdf() async =>
      saveBytes('scan_${stamp()}.pdf', await imagesToPdf(imgs));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, widget.ocr ? 'ocr' : 'scan'))),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        Row(children: [
          Expanded(
              child: FilledButton.icon(
                  onPressed: scan,
                  icon: const Icon(Icons.document_scanner),
                  label: Text(tr(context, 'scan_btn')))),
          const SizedBox(width: 8),
          Expanded(
              child: OutlinedButton.icon(
                  onPressed: fromGallery,
                  icon: const Icon(Icons.photo_library),
                  label: Text(tr(context, 'gallery')))),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final p in imgs)
            Stack(children: [
              Image.file(File(p), width: 100, height: 140, fit: BoxFit.cover),
              Positioned(
                  top: 0,
                  right: 0,
                  child: InkWell(
                      onTap: () => setState(() => imgs.remove(p)),
                      child: const CircleAvatar(
                          radius: 11, child: Icon(Icons.close, size: 14)))),
            ]),
        ]),
        if (imgs.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(spacing: 8, children: [
            ActionChip(
                avatar: const Icon(Icons.picture_as_pdf, size: 18),
                label: Text(tr(context, 'make_pdf')),
                onPressed: () async {
                  final f = await makePdf();
                  if (!mounted) return;
                  Navigator.push(context,
                      MaterialPageRoute(builder: (_) => PdfViewerPage(f.path)));
                }),
            ActionChip(
                avatar: const Icon(Icons.text_snippet, size: 18),
                label: Text(tr(context, 'run_ocr')),
                onPressed: runOcr),
            ActionChip(
                avatar: const Icon(Icons.share, size: 18),
                label: Text(tr(context, 'share')),
                onPressed: () async => shareFile((await makePdf()).path)),
          ]),
        ],
        if (busy) const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
        if (text.isNotEmpty) ...[
          const SizedBox(height: 12),
          Card(child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(text))),
          FilledButton.tonal(
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => WriterPage(initial: text))),
              child: Text(tr(context, 'to_writer'))),
        ],
      ]),
    );
  }
}

// ---- sheets.dart ----
class Sheet {
  final Map<String, String> raw = {};
  static const cols = 10;
  static const rows = 40;
  static String id(int c, int r) => '${String.fromCharCode(65 + c)}${r + 1}';
  static int colOf(String id) {
    var n = 0;
    for (final ch in id.replaceAll(RegExp(r'\d'), '').toUpperCase().codeUnits) {
      n = n * 26 + (ch - 64);
    }
    return n - 1;
  }

  static int rowOf(String id) => int.parse(id.replaceAll(RegExp(r'[A-Za-z]'), '')) - 1;

  static String fmt(double v) => v == v.roundToDouble()
      ? v.toInt().toString()
      : double.parse(v.toStringAsFixed(4)).toString();

  String show(String id) {
    final r = raw[id] ?? '';
    if (!r.startsWith('=')) return r;
    final v = eval(id);
    return v == null ? '#ERR' : fmt(v);
  }

  double? eval(String id) {
    try {
      final p = _P(this, raw[id]!.substring(1), {id});
      final v = p.expr();
      p.ws();
      return p.i == p.s.length ? v : null;
    } catch (_) {
      return null;
    }
  }

  double num(String id, Set<String> st) {
    final r = raw[id] ?? '';
    if (r.isEmpty) return 0;
    if (!r.startsWith('=')) return double.tryParse(r) ?? 0;
    if (st.contains(id)) throw 'cycle';
    st.add(id);
    final v = _P(this, r.substring(1), st).expr();
    st.remove(id);
    return v;
  }

  List<double> range(String a, String b, Set<String> st) {
    final out = <double>[];
    final c1 = math.min(colOf(a), colOf(b)), c2 = math.max(colOf(a), colOf(b));
    final r1 = math.min(rowOf(a), rowOf(b)), r2 = math.max(rowOf(a), rowOf(b));
    for (var r = r1; r <= r2; r++) {
      for (var c = c1; c <= c2; c++) {
        final k = id(c, r);
        final v = raw[k] ?? '';
        if (v.isEmpty) continue;
        if (v.startsWith('=') || double.tryParse(v) != null) out.add(num(k, st));
      }
    }
    return out;
  }

  static Sheet fromCsv(String t) {
    final s = Sheet();
    final lines = t.split(RegExp(r'\r?\n'));
    for (var r = 0; r < lines.length; r++) {
      final cells = lines[r].split(',');
      for (var c = 0; c < cells.length && c < 26; c++) {
        var v = cells[c].trim();
        if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
          v = v.substring(1, v.length - 1);
        }
        if (v.isNotEmpty) s.raw[id(c, r)] = v;
      }
    }
    return s;
  }

  String toCsv() {
    var mr = 0, mc = 0;
    for (final k in raw.keys) {
      mr = math.max(mr, rowOf(k) + 1);
      mc = math.max(mc, colOf(k) + 1);
    }
    final b = StringBuffer();
    for (var r = 0; r < mr; r++) {
      b.writeln(List.generate(mc, (c) {
        final v = show(id(c, r));
        return v.contains(',') || v.contains('"') ? '"${v.replaceAll('"', '""')}"' : v;
      }).join(','));
    }
    return b.toString();
  }

  List<int> toXlsx() {
    final keys = raw.keys.where((k) => (raw[k] ?? '').isNotEmpty).toList()
      ..sort((a, b) {
        final r = rowOf(a).compareTo(rowOf(b));
        return r != 0 ? r : colOf(a).compareTo(colOf(b));
      });
    final b = StringBuffer();
    int? cur;
    for (final k in keys) {
      final v = raw[k]!;
      final r = rowOf(k) + 1;
      if (cur != r) {
        if (cur != null) b.write('</row>');
        b.write('<row r="$r">');
        cur = r;
      }
      if (v.startsWith('=')) {
        final ev = eval(k);
        final val = ev == null ? '' : '<v>$ev</v>';
        b.write('<c r="$k"><f>${xmlEsc(v.substring(1))}</f>$val</c>');
      } else if (double.tryParse(v) != null) {
        b.write('<c r="$k"><v>$v</v></c>');
      } else {
        b.write('<c r="$k" t="inlineStr"><is><t>${xmlEsc(v)}</t></is></c>');
      }
    }
    if (cur != null) b.write('</row>');
    const ns = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    return zipFiles({
      '[Content_Types].xml':
          '$xmlHead<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>',
      '_rels/.rels':
          '$xmlHead<Relationships xmlns="$relNs"><Relationship Id="rId1" Type="$docRel" Target="xl/workbook.xml"/></Relationships>',
      'xl/workbook.xml':
          '$xmlHead<workbook xmlns="$ns" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>',
      'xl/_rels/workbook.xml.rels':
          '$xmlHead<Relationships xmlns="$relNs"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>',
      'xl/worksheets/sheet1.xml':
          '$xmlHead<worksheet xmlns="$ns"><sheetData>$b</sheetData></worksheet>',
    });
  }
}

class _P {
  final Sheet sh;
  final String s;
  final Set<String> st;
  int i = 0;
  _P(this.sh, this.s, this.st);

  void ws() {
    while (i < s.length && s[i] == ' ') {
      i++;
    }
  }

  double expr() {
    var v = term();
    while (true) {
      ws();
      if (i < s.length && (s[i] == '+' || s[i] == '-')) {
        final o = s[i++];
        final r = term();
        v = o == '+' ? v + r : v - r;
      } else {
        return v;
      }
    }
  }

  double term() {
    var v = factor();
    while (true) {
      ws();
      if (i < s.length && (s[i] == '*' || s[i] == '/')) {
        final o = s[i++];
        final r = factor();
        v = o == '*' ? v * r : v / r;
      } else {
        return v;
      }
    }
  }

  double factor() {
    ws();
    if (i >= s.length) throw 'e';
    if (s[i] == '-') {
      i++;
      return -factor();
    }
    if (s[i] == '(') {
      i++;
      final v = expr();
      ws();
      if (i >= s.length || s[i] != ')') throw 'e';
      i++;
      return v;
    }
    final m = RegExp(r'^([A-Za-z]+)(\d*)').firstMatch(s.substring(i));
    if (m != null) {
      final name = m.group(1)!.toUpperCase();
      final digits = m.group(2)!;
      i += m.group(0)!.length;
      if (digits.isEmpty) {
        ws();
        if (i >= s.length || s[i] != '(') throw 'e';
        i++;
        final vals = <double>[];
        while (true) {
          ws();
          vals.addAll(arg());
          ws();
          if (i >= s.length) throw 'e';
          if (s[i] == ',') {
            i++;
            continue;
          }
          if (s[i] == ')') {
            i++;
            break;
          }
          throw 'e';
        }
        return _fn(name, vals);
      }
      return sh.num('$name$digits', st);
    }
    final n = RegExp(r'^\d+(\.\d+)?').firstMatch(s.substring(i));
    if (n == null) throw 'e';
    i += n.group(0)!.length;
    return double.parse(n.group(0)!);
  }

  List<double> arg() {
    final m = RegExp(r'^([A-Za-z]+\d+):([A-Za-z]+\d+)').firstMatch(s.substring(i));
    if (m != null) {
      i += m.group(0)!.length;
      return sh.range(m.group(1)!.toUpperCase(), m.group(2)!.toUpperCase(), st);
    }
    return [expr()];
  }

  double _fn(String n, List<double> v) {
    switch (n) {
      case 'SUM':
        return v.fold(0.0, (a, b) => a + b);
      case 'AVERAGE':
        if (v.isEmpty) throw 'e';
        return v.fold(0.0, (a, b) => a + b) / v.length;
      case 'MIN':
        return v.reduce(math.min);
      case 'MAX':
        return v.reduce(math.max);
      case 'COUNT':
        return v.length.toDouble();
      default:
        throw 'e';
    }
  }
}

class SheetsPage extends StatefulWidget {
  final Sheet? initial;
  const SheetsPage({super.key, this.initial});
  @override
  State<SheetsPage> createState() => _SheetsState();
}

class _SheetsState extends State<SheetsPage> {
  late final Sheet sh = widget.initial ?? Sheet();
  String sel = 'A1';
  final fb = TextEditingController();

  void setCell(String v) {
    setState(() {
      if (v.isEmpty) {
        sh.raw.remove(sel);
      } else {
        sh.raw[sel] = v;
      }
    });
  }

  Widget cell(String text, {String? key, bool head = false}) {
    final selected = key != null && key == sel;
    return GestureDetector(
      onTap: key == null
          ? null
          : () => setState(() {
                sel = key;
                fb.text = sh.raw[key] ?? '';
              }),
      child: Container(
        width: head && key == null && text.length < 3 && int.tryParse(text) != null ? 36 : 84,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: head ? Theme.of(context).colorScheme.surfaceContainerHighest : null,
          border: Border.all(
              color: selected ? Theme.of(context).colorScheme.primary : Colors.grey.withOpacity(.4),
              width: selected ? 2 : .5),
        ),
        child: Text(text, overflow: TextOverflow.ellipsis, maxLines: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'sheets')), actions: [
        PopupMenuButton<String>(
          onSelected: (v) async {
            final c = context;
            final f = v == 'csv'
                ? await saveBytes('sheet_${stamp()}.csv', utf8.encode(sh.toCsv()))
                : await saveBytes('sheet_${stamp()}.xlsx', sh.toXlsx());
            if (c.mounted) toast(c, tr(c, 'saved'));
            await shareFile(f.path);
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: 'xlsx', child: Text(tr(context, 'export_xlsx'))),
            PopupMenuItem(value: 'csv', child: Text(tr(context, 'export_csv'))),
          ],
        ),
      ]),
      body: Directionality(
        textDirection: TextDirection.ltr,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              SizedBox(width: 48, child: Text(sel, style: const TextStyle(fontWeight: FontWeight.bold))),
              Expanded(
                  child: TextField(
                      controller: fb,
                      onChanged: setCell,
                      decoration: InputDecoration(
                          isDense: true,
                          border: const OutlineInputBorder(),
                          hintText: tr(context, 'cell')))),
            ]),
          ),
          Expanded(
            child: SingleChildScrollView(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Column(children: [
                  Row(children: [
                    cell('', head: true),
                    for (var c = 0; c < Sheet.cols; c++) cell(String.fromCharCode(65 + c), head: true),
                  ]),
                  for (var r = 0; r < Sheet.rows; r++)
                    Row(children: [
                      cell('${r + 1}', head: true),
                      for (var c = 0; c < Sheet.cols; c++)
                        cell(sh.show(Sheet.id(c, r)), key: Sheet.id(c, r)),
                    ]),
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

// ---- slides.dart ----
class Slide {
  String title;
  String body;
  Slide(this.title, this.body);
}

class SlidesPage extends StatefulWidget {
  const SlidesPage({super.key});
  @override
  State<SlidesPage> createState() => _SlidesState();
}

class _SlidesState extends State<SlidesPage> {
  static const themes = [0xFF1565C0, 0xFF2E7D32, 0xFFC62828, 0xFF37474F];
  final slides = [Slide('', '')];
  int idx = 0, ci = 0;
  final tc = TextEditingController();
  final bc = TextEditingController();

  void select(int i) {
    setState(() {
      idx = i;
      tc.text = slides[i].title;
      bc.text = slides[i].body;
    });
  }

  Future<void> export() async {
    final f = await arabicFont();
    final doc = pw.Document();
    for (final s in slides) {
      final rtl = hasArabic(s.title + s.body);
      doc.addPage(pw.Page(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: pw.EdgeInsets.zero,
        theme: f == null ? null : pw.ThemeData.withFont(base: f, bold: f),
        build: (_) => pw.Container(
          color: PdfColor.fromInt(themes[ci]),
          padding: const pw.EdgeInsets.all(40),
          child: pw.Directionality(
            textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text(s.title, style: const pw.TextStyle(color: PdfColors.white, fontSize: 36)),
              pw.SizedBox(height: 20),
              pw.Text(s.body, style: const pw.TextStyle(color: PdfColors.white, fontSize: 22)),
            ]),
          ),
        ),
      ));
    }
    final file = await saveBytes('slides_${stamp()}.pdf', await doc.save());
    if (!mounted) return;
    toast(context, tr(context, 'saved'));
    Navigator.push(context, MaterialPageRoute(builder: (_) => PdfViewerPage(file.path)));
  }

  @override
  Widget build(BuildContext context) {
    final s = slides[idx];
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'slides')), actions: [
        IconButton(icon: const Icon(Icons.picture_as_pdf), tooltip: tr(context, 'export_pdf'), onPressed: export),
      ]),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: Container(
            color: Color(themes[ci]),
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.title, style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Expanded(child: Text(s.body, style: const TextStyle(color: Colors.white, fontSize: 15), overflow: TextOverflow.fade)),
            ]),
          ),
        ),
        const SizedBox(height: 8),
        Row(children: [
          for (var i = 0; i < themes.length; i++)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: GestureDetector(
                onTap: () => setState(() => ci = i),
                child: CircleAvatar(
                    backgroundColor: Color(themes[i]),
                    radius: 14,
                    child: ci == i ? const Icon(Icons.check, size: 16, color: Colors.white) : null),
              ),
            ),
        ]),
        const SizedBox(height: 8),
        TextField(
            controller: tc,
            onChanged: (v) => setState(() => s.title = v),
            decoration: InputDecoration(labelText: tr(context, 'title'), border: const OutlineInputBorder())),
        const SizedBox(height: 8),
        TextField(
            controller: bc,
            maxLines: 5,
            onChanged: (v) => setState(() => s.body = v),
            decoration: InputDecoration(labelText: tr(context, 'body'), border: const OutlineInputBorder())),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          for (var i = 0; i < slides.length; i++)
            ChoiceChip(label: Text('${i + 1}'), selected: i == idx, onSelected: (_) => select(i)),
          ActionChip(
              avatar: const Icon(Icons.add, size: 18),
              label: Text(tr(context, 'add_slide')),
              onPressed: () {
                slides.add(Slide('', ''));
                select(slides.length - 1);
              }),
          if (slides.length > 1)
            ActionChip(
                avatar: const Icon(Icons.delete, size: 18),
                label: Text(tr(context, 'del')),
                onPressed: () {
                  slides.removeAt(idx);
                  select(idx > 0 ? idx - 1 : 0);
                }),
        ]),
      ]),
    );
  }
}

// ---- storage.dart ----
Future<Directory> appDir() async {
  final base = await getApplicationDocumentsDirectory();
  final d = Directory('${base.path}/DocuHub');
  if (!await d.exists()) await d.create(recursive: true);
  return d;
}

String stamp() => DateTime.now().millisecondsSinceEpoch.toString();

Future<File> saveBytes(String name, List<int> bytes) async {
  final d = await appDir();
  return File('${d.path}/$name').writeAsBytes(bytes);
}

Future<void> shareFile(String path) => Share.shareXFiles([XFile(path)]);

void toast(BuildContext c, String m) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));

Future<List<String>> pickFiles(List<String> ext, {bool multi = false}) async {
  final r = await FilePicker.platform.pickFiles(
      type: FileType.custom, allowedExtensions: ext, allowMultiple: multi);
  return r == null ? <String>[] : r.paths.whereType<String>().toList();
}

Future<String?> askText(BuildContext c, String label, {bool obscure = false}) {
  final ctl = TextEditingController();
  return showDialog<String>(
    context: c,
    builder: (d) => AlertDialog(
      content: TextField(
          controller: ctl,
          obscureText: obscure,
          autofocus: true,
          decoration: InputDecoration(labelText: label)),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(d),
            child: Text(MaterialLocalizations.of(d).cancelButtonLabel)),
        TextButton(
            onPressed: () => Navigator.pop(d, ctl.text),
            child: Text(MaterialLocalizations.of(d).okButtonLabel)),
      ],
    ),
  );
}

// ---- writer.dart ----
class WriterPage extends StatefulWidget {
  final String initial;
  final String name;
  const WriterPage({super.key, this.initial = '', this.name = ''});
  @override
  State<WriterPage> createState() => _WriterState();
}

class _WriterState extends State<WriterPage> {
  late final TextEditingController title = TextEditingController(text: widget.name);
  late final TextEditingController body = TextEditingController(text: widget.initial);
  double size = 16;

  String get fname => title.text.trim().isEmpty ? 'doc_${stamp()}' : title.text.trim();

  @override
  Widget build(BuildContext context) {
    final words = body.text.trim().isEmpty ? 0 : body.text.trim().split(RegExp(r'\s+')).length;
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'writer')), actions: [
        IconButton(
            icon: const Icon(Icons.text_decrease),
            onPressed: () => setState(() => size = (size - 2).clamp(10, 40).toDouble())),
        IconButton(
            icon: const Icon(Icons.text_increase),
            onPressed: () => setState(() => size = (size + 2).clamp(10, 40).toDouble())),
        PopupMenuButton<String>(
          onSelected: (v) async {
            final c = context;
            if (v == 'txt') {
              final f = await saveBytes('$fname.txt', utf8.encode(body.text));
              if (c.mounted) toast(c, tr(c, 'saved'));
              await shareFile(f.path);
            } else if (v == 'pdf') {
              final f = await saveBytes('$fname.pdf', await textToPdf(title.text, body.text));
              if (c.mounted) toast(c, tr(c, 'saved'));
              await shareFile(f.path);
            } else {
              final f = await saveBytes('$fname.docx', buildDocx(body.text));
              if (c.mounted) toast(c, tr(c, 'saved'));
              await shareFile(f.path);
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: 'txt', child: Text('${tr(context, 'save')} TXT')),
            PopupMenuItem(value: 'pdf', child: Text(tr(context, 'export_pdf'))),
            PopupMenuItem(value: 'docx', child: Text(tr(context, 'export_docx'))),
          ],
        ),
      ]),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(children: [
          TextField(
              controller: title,
              decoration: InputDecoration(labelText: tr(context, 'title'))),
          const SizedBox(height: 8),
          Expanded(
            child: TextField(
              controller: body,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: TextStyle(fontSize: size),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                  border: const OutlineInputBorder(), hintText: tr(context, 'body')),
            ),
          ),
          Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Text('${tr(context, 'words')}: $words')),
        ]),
      ),
    );
  }
}

// ---- main.dart ----
void main() => runApp(const DocuHub());

class DocuHub extends StatelessWidget {
  const DocuHub({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Locale>(
        valueListenable: localeN,
        builder: (_, loc, __) => ValueListenableBuilder<ThemeMode>(
          valueListenable: themeN,
          builder: (_, tm, __) => MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: loc,
            themeMode: tm,
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF1565C0)),
            darkTheme: ThemeData(
                useMaterial3: true,
                brightness: Brightness.dark,
                colorSchemeSeed: const Color(0xFF1565C0)),
            home: const Home(),
          ),
        ),
      );
}

class Home extends StatelessWidget {
  const Home({super.key});

  Widget tile(BuildContext c, IconData i, String k, Widget page) => Card(
        child: InkWell(
          onTap: () => Navigator.push(c, MaterialPageRoute(builder: (_) => page)),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(i, size: 40, color: Theme.of(c).colorScheme.primary),
            const SizedBox(height: 8),
            Text(tr(c, k), textAlign: TextAlign.center),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr(context, 'app')), actions: [
        IconButton(
            icon: const Icon(Icons.dark_mode),
            onPressed: () => themeN.value =
                Theme.of(context).brightness == Brightness.dark ? ThemeMode.light : ThemeMode.dark),
        TextButton(
            onPressed: () => localeN.value =
                localeN.value.languageCode == 'ar' ? const Locale('en') : const Locale('ar'),
            child: Text(tr(context, 'lang'))),
      ]),
      body: GridView.count(
        crossAxisCount: 2,
        padding: const EdgeInsets.all(16),
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        children: [
          tile(context, Icons.document_scanner, 'scan', const ScanPage()),
          tile(context, Icons.text_snippet, 'ocr', const ScanPage(ocr: true)),
          tile(context, Icons.edit_document, 'writer', const WriterPage()),
          tile(context, Icons.table_chart, 'sheets', const SheetsPage()),
          tile(context, Icons.slideshow, 'slides', const SlidesPage()),
          tile(context, Icons.picture_as_pdf, 'pdf', const PdfToolsPage()),
          tile(context, Icons.swap_horiz, 'convert', const ConvertPage()),
          tile(context, Icons.folder, 'files', const FilesPage()),
        ],
      ),
    );
  }
}

// ---- strings ----
final localeN = ValueNotifier<Locale>(const Locale('ar'));
final themeN = ValueNotifier<ThemeMode>(ThemeMode.system);

const _s = <String, Map<String, String>>{
  'en': {
    'app': 'DocuHub', 'lang': 'عربي', 'scan': 'Scan document', 'ocr': 'Extract text (OCR)',
    'writer': 'Writer', 'sheets': 'Spreadsheets', 'slides': 'Presentations', 'pdf': 'PDF tools',
    'convert': 'Convert', 'files': 'My files', 'save': 'Save', 'share': 'Share', 'saved': 'Saved',
    'scan_btn': 'Scan', 'gallery': 'From gallery', 'make_pdf': 'Create PDF', 'run_ocr': 'Read text',
    'to_writer': 'Edit in Writer', 'merge': 'Merge PDFs', 'split': 'Extract pages',
    'lock': 'Password protect', 'watermark': 'Watermark', 'compress': 'Compress', 'view': 'Open PDF',
    'range_hint': 'Pages, e.g. 2-5', 'password': 'Password', 'wm_text': 'Watermark text',
    'title': 'Title', 'body': 'Content', 'add_slide': 'Add slide', 'del': 'Delete',
    'export_pdf': 'Export PDF', 'export_docx': 'Export Word', 'export_xlsx': 'Export Excel',
    'export_csv': 'Save CSV', 'img2pdf': 'Images to PDF', 'txt2pdf': 'Text to PDF',
    'txt2docx': 'Text to Word', 'csv2xlsx': 'CSV to Excel', 'docx2pdf': 'Word to PDF',
    'docx2txt': 'Word to text', 'pdf2txt': 'PDF to text', 'empty': 'Nothing here yet',
    'working': 'Working…', 'cell': 'Cell value (or =SUM(A1:A5))', 'words': 'Words',
  },
  'ar': {
    'app': 'دوكيوهب', 'lang': 'EN', 'scan': 'مسح مستند', 'ocr': 'استخراج النص (OCR)',
    'writer': 'المحرر', 'sheets': 'الجداول', 'slides': 'العروض التقديمية', 'pdf': 'أدوات PDF',
    'convert': 'تحويل الملفات', 'files': 'ملفاتي', 'save': 'حفظ', 'share': 'مشاركة', 'saved': 'تم الحفظ',
    'scan_btn': 'مسح', 'gallery': 'من المعرض', 'make_pdf': 'إنشاء PDF', 'run_ocr': 'قراءة النص',
    'to_writer': 'تعديل في المحرر', 'merge': 'دمج ملفات PDF', 'split': 'استخراج صفحات',
    'lock': 'حماية بكلمة مرور', 'watermark': 'علامة مائية', 'compress': 'ضغط', 'view': 'فتح PDF',
    'range_hint': 'الصفحات مثل 2-5', 'password': 'كلمة المرور', 'wm_text': 'نص العلامة المائية',
    'title': 'العنوان', 'body': 'المحتوى', 'add_slide': 'إضافة شريحة', 'del': 'حذف',
    'export_pdf': 'تصدير PDF', 'export_docx': 'تصدير Word', 'export_xlsx': 'تصدير Excel',
    'export_csv': 'حفظ CSV', 'img2pdf': 'صور إلى PDF', 'txt2pdf': 'نص إلى PDF',
    'txt2docx': 'نص إلى Word', 'csv2xlsx': 'CSV إلى Excel', 'docx2pdf': 'Word إلى PDF',
    'docx2txt': 'Word إلى نص', 'pdf2txt': 'PDF إلى نص', 'empty': 'لا توجد ملفات بعد',
    'working': 'جاري التنفيذ…', 'cell': 'قيمة الخلية (أو =SUM(A1:A5))', 'words': 'كلمات',
  },
};

String tr(BuildContext c, String k) {
  final l = Localizations.localeOf(c).languageCode;
  return _s[l]?[k] ?? _s['en']![k] ?? k;
}
