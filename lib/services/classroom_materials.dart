import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';

import 'classroom_answer.dart';

enum CoursePlatform {
  chaoxing('学习通', 'chaoxing.com', 'https://i.chaoxing.com/'),
  rain('雨课堂', 'yuketang.cn', 'https://www.yuketang.cn/v2/web/index');

  final String label;
  final String domain;
  final String home;
  const CoursePlatform(this.label, this.domain, this.home);

  bool owns(Uri url) =>
      url.scheme == 'https' &&
      url.port == 443 &&
      url.userInfo.isEmpty &&
      (url.host == domain || url.host.endsWith('.$domain'));

  bool allowsPortalNavigation(Uri url, {required bool mainFrame}) {
    if (url.toString() == 'about:blank') return true;
    if (url.scheme != 'https' || url.port != 443 || url.userInfo.isNotEmpty) {
      return false;
    }
    if (!mainFrame) return url.host.isNotEmpty;
    return owns(url) ||
        url.host == 'cas.hfut.edu.cn' ||
        (this == rain && url.host == 'open.weixin.qq.com');
  }
}

class ClassroomLink {
  final CoursePlatform platform;
  final String title;
  final Uri url;

  const ClassroomLink(this.platform, this.title, this.url);

  static ClassroomLink? parse(String title, String address) {
    final name = title.trim();
    if (name.isEmpty || name.length > 80 || address.length > 2048) return null;
    final url = Uri.tryParse(address.trim());
    if (url == null) return null;
    final platform = CoursePlatform.values
        .where((p) => p.owns(url))
        .firstOrNull;
    if (platform == null) return null;
    return ClassroomLink(platform, name, url);
  }

  static ClassroomLink? fromJson(Object? value) {
    if (value case {'title': String title, 'url': String url}) {
      return parse(title, url);
    }
    return null;
  }

  Map<String, String> toJson() => {'title': title, 'url': url.toString()};
}

class ClassroomDeck {
  final String title;
  final List<ClassroomSlide> slides;

  const ClassroomDeck(this.title, this.slides);

  static ClassroomDeck parse(String json) {
    var value = jsonDecode(json);
    if (value is Map && value['slides'] is! List) value = value['data'];
    if (value is! Map || value['slides'] is! List) {
      throw StateError('请选择包含 slides 的课件 JSON。');
    }
    final raw = value['slides'] as List;
    if (raw.length > 1000) throw StateError('课件最多支持 1000 页。');
    final slides = raw.whereType<Map>().map(ClassroomSlide.fromJson).toList();
    if (slides.isEmpty) throw StateError('课件没有可浏览的页面。');
    final title = classroomPlainText(value['title']);
    return ClassroomDeck(title.isEmpty ? '未命名课件' : title, slides);
  }
}

class ClassroomSlide {
  final Uri? cover;
  final String text;
  final String note;
  final String question;

  const ClassroomSlide(this.cover, this.text, this.note, this.question);

  factory ClassroomSlide.fromJson(Map value) {
    final covers = [
      value['cover'],
      value['coverAlt'],
      value['thumbnail'],
    ].whereType<String>();
    final cover = covers
        .map(Uri.tryParse)
        .whereType<Uri>()
        .where(CoursePlatform.rain.owns)
        .firstOrNull;
    final shapes = value['shapes'];
    final text = shapes is List
        ? shapes
              .whereType<Map>()
              .map((shape) => classroomPlainText(shape['Text']))
              .where((text) => text.isNotEmpty)
              .join('\n')
        : '';
    return ClassroomSlide(
      cover,
      text,
      classroomPlainText(value['note']),
      classroomProblemText(value['problem']),
    );
  }
}

Future<String?> pickClassroomJson(String title) async {
  final picked = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['json'],
    dialogTitle: title,
  );
  if (picked == null) return null;
  final path = picked.files.single.path;
  if (path == null) throw StateError('无法读取所选文件。');
  final file = File(path);
  if (await file.length() > 16 * 1024 * 1024) {
    throw StateError('课件 JSON 最大支持 16 MB。');
  }
  return file.readAsString();
}
