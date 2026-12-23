# TungBox 项目开发约定

## 编译版本号（每次代码修改必做）

- 每次代码改动提交 Git commit 前，必须将内部编译版本号递增 1（四位补零格式，如 `0324` → `0325`）：
  1. 更新 `Sources/TungBox/Core/AppMetadata.swift` 中的 `TungBoxVersion.build`。
  2. 同步更新 `README.md` 中的 `当前编译版本 **x.y.z(XXXX)**`。
  3. 在 commit message 末尾附带 `(XXXX)`（例如 `feat: ... (0325)`）。
- 纯文档、注释等非代码修改无需递增编译版本号。
