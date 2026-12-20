import SwiftUI

struct UnlockView: View {
    @EnvironmentObject private var model: AppModel
    @State private var password = ""
    @State private var isUnlocking = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill").font(.system(size: 42)).foregroundStyle(.secondary)
            Text("解锁账号数据").font(.title2).fontWeight(.semibold)
            Text(model.pendingPasswordAccountID ?? model.selectedAccountID).font(.caption).foregroundStyle(.secondary)
            SecureField("请输入数据密码", text: $password)
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
                .onSubmit { submit() }
            if let error = model.passwordErrorMessage {
                Text(error).foregroundStyle(.red).font(.caption)
            }
            Button {
                submit()
            } label: {
                Label(isUnlocking ? "正在解锁…" : "解锁", systemImage: "lock.open")
                    .frame(width: 160)
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.borderedProminent)
            .disabled(password.isEmpty || isUnlocking)
            Button("取消并返回账号列表") {
                model.needsPassword = false
            }
            .buttonStyle(.link)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func submit() {
        guard !isUnlocking else { return }
        isUnlocking = true
        Task {
            _ = await model.unlock(password: password)
            isUnlocking = false
        }
    }
}
