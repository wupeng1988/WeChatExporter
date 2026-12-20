#!/usr/bin/env python3
"""fig 阿里云盘辅助脚本（基于 aligo）。

命令:
  check-token                         检查本地 token 是否有效（必要时自动刷新）
  login-qr                            生成二维码并流式输出登录事件（JSON lines）
  ensure-folder <remote_path>         确保远端目录存在，返回 file_id
  upload <local_path> <remote_path> <file_name>
  list <remote_path>
  delete <file_id>

所有命令向 stdout 输出 JSON（login-qr 为逐行 JSON 事件），日志输出到 stderr。
token 由 aligo 持久化在 ~/.aligo/<name>.json（refresh_token 轮换由 aligo 自动保存）。
"""
import base64
import json
import os
import sys
import time

TOKEN_NAME = os.environ.get("FIG_ALIYUN_TOKEN_NAME", "fig")
TOKEN_PATH = os.path.expanduser("~/.aligo/%s.json" % TOKEN_NAME)


def emit(obj):
    print(json.dumps(obj, ensure_ascii=False), flush=True)


def fail(msg, code=1):
    emit({"error": msg})
    sys.exit(code)


def get_client():
    try:
        from aligo import Aligo
    except Exception as e:
        fail("未安装 aligo：%s" % e)
    if not os.path.exists(TOKEN_PATH):
        fail("未登录：缺少阿里云盘 token，请扫码授权。")
    try:
        return Aligo(name=TOKEN_NAME, re_login=False)
    except Exception as e:
        text = str(e)
        fail("阿里云盘 token 无效或已过期，请重新扫码授权：%s" % text)


def find_child(ali, parent_id, name, want_folder=None):
    try:
        items = ali.get_file_list(parent_file_id=parent_id)
    except Exception as e:
        text = str(e)
        if "401" in text or "token" in text.lower() or "refresh" in text.lower():
            fail("阿里云盘 token 无效或已过期，请重新扫码授权：%s" % text)
        fail("获取目录失败：%s" % e)
    for item in items:
        if item.name == name:
            if want_folder is True and getattr(item, "type", "") != "folder":
                continue
            return item
    return None


def ensure_folder(ali, remote_path):
    parts = [p for p in remote_path.split("/") if p]
    parent_id = "root"
    for part in parts:
        item = find_child(ali, parent_id, part, want_folder=True)
        if item is None:
            try:
                item = ali.create_folder(name=part, parent_file_id=parent_id)
            except Exception as e:
                fail("创建目录失败（%s）：%s" % (part, e))
            time.sleep(0.5)
        parent_id = item.file_id
    return parent_id


def cmd_check_token():
    if not os.path.exists(TOKEN_PATH):
        fail("未登录：缺少阿里云盘 token，请扫码授权。")
    ali = get_client()
    try:
        user = ali.get_user()
    except Exception as e:
        fail("阿里云盘 token 无效或已过期，请重新扫码授权：%s" % e)
    emit({
        "ok": True,
        "user_name": getattr(user, "user_name", "") or "",
        "nick_name": getattr(user, "nick_name", "") or "",
    })


def cmd_login_qr():
    try:
        import requests
        from aligo.core.Config import (
            AUTH_HOST, PASSPORT_HOST, CLIENT_ID, UNI_PARAMS, UNI_HEADERS,
            V2_OAUTH_AUTHORIZE, NEWLOGIN_QRCODE_GENERATE_DO, NEWLOGIN_QRCODE_QUERY_DO,
        )
    except Exception as e:
        fail("未安装 aligo 或依赖缺失：%s" % e)
    session = requests.session()
    session.trust_env = False
    session.headers.update(UNI_HEADERS)
    try:
        session.get(
            AUTH_HOST + V2_OAUTH_AUTHORIZE,
            params={
                "login_type": "custom",
                "response_type": "code",
                "redirect_uri": "https://www.aliyundrive.com/sign/callback",
                "client_id": CLIENT_ID,
                "state": r'{"origin":"file://"}',
            },
            stream=True,
            timeout=30,
        ).close()
        resp = session.get(PASSPORT_HOST + NEWLOGIN_QRCODE_GENERATE_DO, params=UNI_PARAMS, timeout=30)
        payload = resp.json()
        data = payload.get("content", {}).get("data") or {}
        qr_link = data.get("codeContent")
        if not qr_link:
            fail("生成登录二维码失败：%s" % str(payload)[:300])
    except Exception as e:
        fail("请求阿里云盘登录二维码失败：%s" % e)

    emit({"event": "qr", "qr_link": qr_link})
    deadline = time.time() + 180
    last_status = None
    while time.time() < deadline:
        try:
            resp = session.post(
                PASSPORT_HOST + NEWLOGIN_QRCODE_QUERY_DO,
                data=data,
                params=UNI_PARAMS,
                timeout=30,
            )
            login_data = resp.json().get("content", {}).get("data") or {}
            status = login_data.get("qrCodeStatus")
        except Exception as e:
            emit({"event": "error", "message": "轮询登录状态失败：%s" % e})
            sys.exit(1)
        if status != last_status:
            if status == "NEW":
                emit({"event": "waiting"})
            elif status == "SCANED":
                emit({"event": "scanned"})
            elif status == "CONFIRMED":
                try:
                    biz_ext = base64.b64decode(login_data["bizExt"]).decode("gb18030")
                    refresh_token = json.loads(biz_ext)["pds_login_result"]["refreshToken"]
                except Exception as e:
                    emit({"event": "error", "message": "解析登录凭证失败：%s" % e})
                    sys.exit(1)
                try:
                    if os.path.exists(TOKEN_PATH):
                        os.remove(TOKEN_PATH)
                    from aligo import Aligo
                    ali = Aligo(name=TOKEN_NAME, refresh_token=refresh_token, re_login=False)
                    user_name = ""
                    nick_name = ""
                    try:
                        user = ali.get_user()
                        user_name = getattr(user, "user_name", "") or ""
                        nick_name = getattr(user, "nick_name", "") or ""
                    except Exception:
                        pass
                    emit({"event": "confirmed", "user_name": user_name, "nick_name": nick_name})
                except Exception as e:
                    emit({"event": "error", "message": "保存登录凭证失败：%s" % e})
                    sys.exit(1)
                return
            elif status in ("EXPIRED", "CANCELED"):
                emit({"event": "expired", "message": "二维码已过期，请重新获取。"})
                sys.exit(1)
            last_status = status
        time.sleep(2)
    emit({"event": "expired", "message": "等待扫码超时，请重新获取二维码。"})
    sys.exit(1)


def main():
    if len(sys.argv) < 2:
        fail("缺少命令")
    cmd = sys.argv[1]
    if cmd == "login-qr":
        cmd_login_qr()
        return
    if cmd == "check-token":
        cmd_check_token()
        return
    if cmd == "login":
        from aligo import Aligo
        Aligo(name=TOKEN_NAME)
        emit({"ok": True})
        return

    ali = get_client()
    if cmd == "ensure-folder":
        if len(sys.argv) < 3:
            fail("缺少路径")
        folder_id = ensure_folder(ali, sys.argv[2])
        emit({"file_id": folder_id})
    elif cmd == "upload":
        if len(sys.argv) < 5:
            fail("参数不足")
        local_path, remote_path, file_name = sys.argv[2], sys.argv[3], sys.argv[4]
        if not os.path.exists(local_path):
            fail("本地文件不存在：%s" % local_path)
        folder_id = ensure_folder(ali, remote_path)
        try:
            resp = ali.upload_file(file_path=local_path, parent_file_id=folder_id, name=file_name)
            file_id = getattr(resp, "file_id", "") or ""
            emit({"file_id": file_id, "name": file_name, "size": os.path.getsize(local_path)})
        except Exception as e:
            text = str(e)
            if "429" in text or "Too Many Requests" in text:
                fail("RATE_LIMIT: %s" % text, 2)
            fail("上传失败：%s" % text)
    elif cmd == "list":
        if len(sys.argv) < 3:
            fail("缺少路径")
        folder_id = ensure_folder(ali, sys.argv[2])
        try:
            items = ali.get_file_list(parent_file_id=folder_id)
        except Exception as e:
            fail("获取目录失败：%s" % e)
        out = []
        for item in items:
            out.append({
                "file_id": getattr(item, "file_id", ""),
                "name": getattr(item, "name", ""),
                "type": getattr(item, "type", ""),
                "size": int(getattr(item, "size", 0) or 0),
                "created_at": str(getattr(item, "created_at", "") or ""),
            })
        emit({"items": out})
    elif cmd == "delete":
        if len(sys.argv) < 3:
            fail("缺少 file_id")
        try:
            ali.delete_file(file_id=sys.argv[2])
            emit({"ok": True})
        except Exception as e:
            text = str(e)
            if "429" in text or "Too Many Requests" in text:
                fail("RATE_LIMIT: %s" % text, 2)
            fail("删除失败：%s" % text)
    else:
        fail("未知命令：%s" % cmd)


if __name__ == "__main__":
    main()
