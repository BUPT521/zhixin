/// JSON 对象随整列写回，保留当前版本不认识的键。
Map<String, Object?> jsonExtras(
  Map<dynamic, dynamic> source,
  Set<String> known,
) => Map.unmodifiable({
  for (final entry in source.entries)
    if (entry.key is String && !known.contains(entry.key))
      entry.key as String: entry.value,
});
