import '../rules/uuid_v7.dart';

/// 用户授权只在当前操作中生效，不能写入设备设置或后续任务。
class SpendRequest {
  const SpendRequest({
    required this.purpose,
    required this.estimate,
    this.newPages,
    this.reusedPages,
    this.pageFrom,
    this.pageTo,
    this.needPaid = true,
  });

  final String purpose;
  final double estimate;
  final int? newPages, reusedPages, pageFrom, pageTo;
  final bool needPaid;
  int get ceiling => estimate.ceil();
}

typedef ConfirmSpend = Future<bool> Function(SpendRequest request);
typedef LookupTask = Future<TaskReceipt?> Function(String taskId);

/// 一轮发送、批量解析或一次向量请求。网络重试保留任务和步骤编号。
class UsageTask {
  UsageTask(this.purpose, {String? id}) : id = id ?? newUuidV7();
  final String id;
  final String purpose;
  int? _consent;
  int _step = 0;

  String nextStep() => (++_step).toString();
  bool get paidAllowed => _consent != null;
  Map<String, String> headers(String step, {int? ceiling}) => {
    'X-Zhixin-Task-Id': id,
    'X-Zhixin-Step-Id': step,
    'X-Zhixin-Purpose': purpose,
    if (paidAllowed) 'X-Zhixin-Allow-Paid': '1',
    if (ceiling ?? _consent case final cap? when cap > 0 || purpose == 'pdf')
      'X-Zhixin-Max-Points': '$cap',
  };

  Future<bool> authorize(num? estimate, ConfirmSpend? ask) async {
    if (estimate == null ||
        !estimate.isFinite ||
        estimate > 1000000 ||
        estimate <= 0 ||
        ask == null ||
        estimate.ceil() <= (_consent ?? 0)) {
      return false;
    }
    final request = SpendRequest(
      purpose: purpose,
      estimate: estimate.toDouble(),
    );
    if (!await ask(request)) return false;
    _consent = request.ceiling;
    return true;
  }
}

enum PaidMode {
  never('只用免费积分'),
  ask('每次询问'),
  auto('自动使用购买积分');

  const PaidMode(this.label);
  final String label;
}

class SpendingPolicy {
  const SpendingPolicy({
    this.mode = PaidMode.ask,
    this.dailyPaidLimit = 0,
    this.backgroundPaid = false,
    this.foregroundReserve = 0,
    this.keyLimits = const {},
  });
  final PaidMode mode;
  final int dailyPaidLimit;
  final bool backgroundPaid;
  final int foregroundReserve;
  final Map<String, int> keyLimits;

  factory SpendingPolicy.fromJson(Map<String, Object?> json) => SpendingPolicy(
    mode: PaidMode.values.byName(json['mode'] as String),
    dailyPaidLimit: json['daily_paid_limit'] as int,
    backgroundPaid: json['background_paid'] as bool,
    foregroundReserve: json['foreground_reserve'] as int,
    keyLimits: (json['key_limits'] as Map?)?.cast<String, int>() ?? const {},
  );

  Map<String, Object?> toJson() => {
    'mode': mode.name,
    'daily_paid_limit': dailyPaidLimit,
    'background_paid': backgroundPaid,
    'foreground_reserve': foregroundReserve,
    'key_limits': keyLimits,
  };

  SpendingPolicy withKeyLimit(String key, int limit) {
    final limits = {...keyLimits};
    if (limit > 0) {
      limits[key] = limit;
    } else {
      limits.remove(key);
    }
    return SpendingPolicy(
      mode: mode,
      dailyPaidLimit: dailyPaidLimit,
      backgroundPaid: backgroundPaid,
      foregroundReserve: foregroundReserve,
      keyLimits: limits,
    );
  }
}

String usagePurposeLabel(String purpose) => switch (purpose) {
  'chat' => '问答',
  'hint' => '提示',
  'explain' => '完整讲解',
  'grade' => '作答批改',
  'query' => '语义检索',
  'document' => '语义索引',
  'pdf' => '图片与 PDF 识别',
  'open' => '个人 API',
  _ => '在线服务',
};

class TaskReceipt {
  TaskReceipt.fromJson(Map<String, Object?> json)
    : id = json['task_id'] as String,
      purpose = json['purpose'] as String,
      isKey = json['is_key'] == true,
      outcome = json['outcome'] as String,
      points = (json['points'] as num).toDouble(),
      freePoints = (json['free_points'] as num).toDouble(),
      paidPoints = (json['paid_points'] as num).toDouble(),
      durationMs = (json['duration_ms'] as num?)?.toInt(),
      createdAt = DateTime.parse(json['created_at'] as String);
  final String id, purpose, outcome;
  final bool isKey;
  final int? durationMs;
  final double points, freePoints, paidPoints;
  final DateTime createdAt;

  String get statusLabel => switch (outcome) {
    'pending' || 'step' => '处理中',
    'success' => '已完成',
    'failed' => '失败',
    'canceled' => '已停止',
    'interrupted' => '已中断',
    'truncated' => '未完成',
    _ => '待核对',
  };
}

class ModelPrices {
  ModelPrices.fromJson(Map<String, Object?> json)
    : version = json['version'].toString(),
      input = (json['input_points'] as num).toDouble(),
      cachedInput = (json['cached_input_points'] as num).toDouble(),
      output = (json['output_points'] as num).toDouble(),
      peakMultiplier = (json['peak_multiplier'] as num).toInt(),
      embedding = (json['embedding_points'] as num).toDouble(),
      page = (json['pdf_page_points'] as num).toDouble(),
      imageTokens = json['image_tokens'] as int;
  final String version;
  final double input, cachedInput, output, embedding, page;
  final int peakMultiplier, imageTokens;
}

class ModelUsage {
  ModelUsage.fromJson(Map<String, Object?> json)
    : policy = SpendingPolicy.fromJson(json['policy'] as Map<String, Object?>),
      freeRemaining = (json['free_remaining'] as num).toDouble(),
      freeUnlimited = json['free_unlimited'] == true,
      reserved = (json['reserved_points'] as num).toDouble(),
      paidUsed = (json['paid_used_points'] as num).toDouble(),
      prices = ModelPrices.fromJson(json['prices'] as Map<String, Object?>),
      tasks = [
        for (final item in json['tasks'] as List? ?? const [])
          TaskReceipt.fromJson(item as Map<String, Object?>),
      ];
  final SpendingPolicy policy;
  final bool freeUnlimited;
  final double freeRemaining, reserved, paidUsed;
  final ModelPrices prices;
  final List<TaskReceipt> tasks;
}

class PdfEstimate {
  PdfEstimate.fromJson(Map<String, Object?> json)
    : missing = json['new_pages'] as int,
      reused = json['reused_pages'] as int,
      maxPoints = (json['max_points'] as num).toDouble();
  final int missing, reused;
  final double maxPoints;
}
