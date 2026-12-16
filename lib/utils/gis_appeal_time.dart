import 'package:intl/intl.dart';

final _minute = DateFormat('dd.MM.yyyy HH:mm');
final _second = DateFormat('dd.MM.yyyy HH:mm:ss');

/// В журнале, карточке и PDF показываем и секунды, если они есть в ГИС.
String gisAppealTime(DateTime date) =>
    (date.second == 0 ? _minute : _second).format(date.toLocal());
