---
date: 2027-01-01
kind: infra
status: draft
---

- 凭据库抽象层落地（接口先行，后端未接）
  新增 credential_vault.dart 定死三态口径（ok/notFound/unavailable）与明文迁移顺序（写新库→回读校验→才清旧明文）；WebDAV 凭据现仍存 prefs 明文，安全等级不变，后端选型待定。
