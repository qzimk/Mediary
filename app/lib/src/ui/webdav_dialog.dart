// MED-IARY CONTRACT
// 职责：维护 webdav_dialog.dart 已声明的公开接口及其现有单一职责。
// 边界：只修改本文件职责内逻辑；跨文件行为变化须同步调用方、实现与测试。
// 红线：不删除既有降级、取消、释放与回归护栏；行为变更必须同步测试。
// 回归：flutter analyze --no-pub；flutter test --no-pub；改动行为必须补或更新对应用例。
// END CONTRACT

/// 添加 WebDAV 存储源：联网阻挡层 + BYOK 凭据 + 测试连接。
///
/// 阻挡层口径（2026-12-31 业主定）：联网/AI 服务前设阻挡层，用户
/// 必须清楚会怎样并同意协议才启用，默认关、可随时关（移除存储源
/// 即撤凭据与同意）。未勾选同意时「测试并连接」禁用、不发起任何
/// 网络请求；文案讲清数据去向（直达用户自备服务器、Mediary 不
/// 中转不上传）与凭据安全等级（本机 prefs 明文，见
/// core/cloud/webdav_credentials.dart）。
library;

import 'package:flutter/material.dart';

import '../core/cloud/webdav_provider.dart';
import '../core/errors/mediary_error.dart';
import '../core/library/storage_source.dart';
import '../design/tokens.dart';
import '../theme.dart';

/// 弹窗结果：登记用的存储源 + 已测通的连接参数。
typedef WebDavAddResult = ({StorageSource source, WebDavConfig config});

Future<WebDavAddResult?> showWebDavAddDialog(BuildContext context) {
  return showDialog<WebDavAddResult>(
    context: context,
    builder: (_) => const _WebDavAddDialog(),
  );
}

class _WebDavAddDialog extends StatefulWidget {
  const _WebDavAddDialog();

  @override
  State<_WebDavAddDialog> createState() => _WebDavAddDialogState();
}

class _WebDavAddDialogState extends State<_WebDavAddDialog> {
  final _url = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _name = TextEditingController();
  bool _consent = false;
  bool _testing = false;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _name.dispose();
    super.dispose();
  }

  WebDavConfig get _config => WebDavConfig(
        baseUrl: _url.text.trim(),
        username: _user.text.trim(),
        password: _pass.text,
      );

  bool get _canConnect =>
      _consent && !_testing && _config.isValid && _pass.text.isNotEmpty;

  Future<void> _connect() async {
    setState(() {
      _testing = true;
      _error = null;
    });
    try {
      await WebDavProvider(_config).testConnection();
      if (!mounted) return;
      final host = _config.baseUri.host;
      final name = _name.text.trim().isEmpty ? 'WebDAV · $host' : _name.text.trim();
      Navigator.pop(context, (
        source: StorageSource(
          id: 'remote:webdav:${_config.baseUri}',
          kind: StorageSourceKind.webdav,
          name: name,
          connected: true,
          // config 只存非敏感标识；账号密码走凭据存储，不进存档 JSON。
          config: {'baseUrl': _config.baseUrl},
        ),
        config: _config,
      ));
    } on MediaryError catch (e) {
      if (mounted) {
        setState(() {
          _testing = false;
          _error = e.message;
        });
      }
    }
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    String? hint,
    bool obscure = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Tx.label),
          const SizedBox(height: 4),
          TextField(
            controller: controller,
            obscureText: obscure,
            style: Tx.body2.copyWith(color: Pal.text),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              isDense: true,
              hintText: hint,
              hintStyle: Tx.faint.copyWith(color: Pal.text4),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
              filled: true,
              fillColor: Pal.veilHover,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Radii.control),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Pal.bg2,
      title: Text('添加 WebDAV', style: TextStyle(fontSize: 15, color: Pal.text)),
      content: SizedBox(
        width: (MediaQuery.sizeOf(context).width - 96).clamp(280.0, 420.0),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '坚果云、Nextcloud 或你自建的 WebDAV 服务器里的文件，'
                '也能进同一个库：先只登记条目，打开时才取回。',
                style: Tx.body2,
              ),
              const SizedBox(height: 12),
              _field('服务器地址', _url,
                  hint: 'https://dav.example.com/dav/'),
              _field('账号', _user),
              _field('密码', _pass, obscure: true),
              _field('显示名（可选）', _name, hint: '我的 NAS'),
              const SizedBox(height: 2),
              // 联网阻挡层：讲清去向与凭据等级，勾选才启用。
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Pal.veilHover,
                  borderRadius: BorderRadius.circular(Radii.control),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('启用前请确认', style: Tx.label),
                    const SizedBox(height: 4),
                    Text(
                      '· Mediary 会联网到你填的服务器（你自备，Mediary '
                      '不中转、不上传你的文件）。\n'
                      '· 账号密码只存这台机器的本机设置文件（明文，'
                      '同一系统用户可读；系统钥匙串存放后续补）。\n'
                      '· 枚举只拿文件名等元数据；打开文件时才下载内容。\n'
                      '· 移除这个存储源即删除凭据并停止联网。',
                      style: Tx.body2,
                    ),
                    const SizedBox(height: 6),
                    InkWell(
                      onTap: () => setState(() => _consent = !_consent),
                      borderRadius: BorderRadius.circular(Radii.control),
                      hoverColor: Pal.veilHover,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Icon(
                              _consent
                                  ? Icons.check_box_outlined
                                  : Icons.check_box_outline_blank,
                              size: 16,
                              color: _consent ? Pal.accent : Pal.text3,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text('我已了解，同意联网并在本机保存凭据',
                                  style: Tx.body2.copyWith(color: Pal.text)),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!,
                    style: Tx.body2.copyWith(color: Pal.danger)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _testing ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: _canConnect ? _connect : null,
          child: Text(_testing ? '正在测试连接…' : '测试并连接'),
        ),
      ],
    );
  }
}
