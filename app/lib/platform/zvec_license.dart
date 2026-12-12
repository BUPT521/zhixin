import 'package:flutter/foundation.dart';

/// 把 zvec C 库的第三方组件许可加入许可页；启动时调用一次。
///
/// 知新不再依赖 pub.dev 上的 zvec Dart 包，而是用 `native/zvec_bridge` 的 C++
/// 桥接层调用 zvec 的 C 库（ADR-0112），因此 C 库的许可要自己补进关于页。正文按
/// zvec v0.9.0 的 NOTICE 与本仓库自带的 Apache-2.0 原文整理（ADR-0022）；下载到的
/// 发布包只有头文件与动态库、不含 NOTICE 与许可原文，升级时按上游仓库的
/// thirdparty/ 目录与 C 库里留下的源码路径复核。
void registerZvecLicense() {
  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks(['zvec'], zvecLicenseText);
  });
}

/// 组件与版本取自 zvec v0.9.0 的 NOTICE 文件；所列许可正文逐字照录，cppjieba
/// 一条的出处见正文说明。
const String zvecLicenseText =
    '''zvec C 库（v0.9.0）以 Apache License 2.0 发布，完整许可原文见
https://github.com/alibaba/zvec/blob/v0.9.0/LICENSE ，本仓库的副本在
app/native/zvec_bridge/third_party/zvec/LICENSE。

第三方组件（按 v0.9.0 的 NOTICE）
---------------------------------
Apache Arrow 21.0.0      Apache-2.0     LIKE 模式分类的判定规则取自其实现
Unicode Character Database  Unicode License V3  标准分词器的码位表由 Unicode 17.0.0 数据生成
pyglass（MIT License）    MIT            LinearPool 与 BlockHeap 的实现改写自它
cppjieba（MIT License）   MIT            中文分词器的实现随 zvec 0.9.0 分发

完整清单与出处见 zvec 上游仓库 v0.9.0 的 thirdparty/ 目录：
https://github.com/alibaba/zvec/tree/v0.9.0/thirdparty

cppjieba 的源码路径出现在分发的 libzvec_c_api.so 里（例如
thirdparty/cppjieba/cppjieba/include/cppjieba/PreFilter.hpp），许可名为 MIT；下载到的
0.9.0 发布包只有头文件与动态库、没有许可原文，所以这一条按上游仓库 v0.9.0 的
thirdparty/cppjieba 目录核对，版权行与许可正文不在本文件复录。

Unicode Character Database（Unicode License V3）
------------------------------------------------
UNICODE LICENSE V3 COPYRIGHT AND PERMISSION NOTICE
Copyright © 1991-2026 Unicode, Inc.
NOTICE TO USER: Carefully read the following legal agreement. BY DOWNLOADING,
INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR SOFTWARE, YOU
UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE TERMS AND
CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT DOWNLOAD, INSTALL,
COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a copy
of data files and any associated documentation (the "Data Files") or software
and any associated documentation (the "Software") to deal in the Data Files
or Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, and/or sell copies of the Data
Files or Software, and to permit persons to whom the Data Files or Software
are furnished to do so, provided that either (a) this copyright and
permission notice appear with all copies of the Data Files or Software, or
(b) this copyright and permission notice appear in associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE BE
LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES, OR
ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER
IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall not
be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written authorization
of the copyright holder.

pyglass（MIT License，Copyright (c) 2023 zh Wang）
-------------------------------------------------
MIT License

Copyright (c) 2023 zh Wang

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.''';
