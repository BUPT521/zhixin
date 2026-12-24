/// 仅用于应用主动给出的格式说明。解码器抛出的 FormatException 可能包含原始输入。
final class UserFormatException extends FormatException {
  const UserFormatException(super.message);
}
