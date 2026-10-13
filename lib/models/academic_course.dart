class AcademicCourse {
  final Map<String, dynamic> raw;
  AcademicCourse(Map<String, dynamic> value) : raw = Map.unmodifiable(value);
  String get id => '${raw['id'] ?? ''}';
  String get name => '${raw['name'] ?? raw['courseName'] ?? '教务课'}';
  String get teacher => '${raw['teacherName'] ?? raw['teacherNames'] ?? ''}';
  String get term => '${raw['termName'] ?? ''}';
  String get organization => '${raw['organizationName'] ?? ''}';
  Map<String, dynamic> toJson() => Map.of(raw);
}
