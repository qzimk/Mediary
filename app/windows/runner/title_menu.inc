
// ---- 标题栏原生菜单（2026-12-29 业主定：菜单要能跨出整个窗口）----
// Flutter 的 MenuAnchor/Overlay 只能画在窗口自己的表面内，窗口探出
// 屏幕或太窄时菜单必被窗口边缘裁掉，钳制落点只是把裁剪换成错位。
// 原生 TrackPopupMenuEx 是系统自己的弹出窗口，天生跨出主窗口、由
// 系统钳进显示器工作区（放不下自动翻边）。owner-draw 把应用菜单的
// 美化档搬过来：图标小圆角底块、分组线、右侧小字、退出危险色；
// 颜色由 Dart 按当前主题传进来，原生不写死主题。
struct TitleMenuItem {
  UINT id;
  const wchar_t* label;
  const wchar_t* hint;
  int icon;  // 0 最大化 1 还原 2 最小化 3 关闭 4 退出 5 放出 6 收起 -1 分隔线
  bool danger;
};
struct TitleMenuState {
  bool active = false;
  double scale = 1.0;
  COLORREF bg = RGB(32, 37, 46), hover = RGB(48, 54, 66),
           chip = RGB(40, 46, 58), danger_chip = RGB(64, 36, 36),
           text = RGB(210, 215, 224), hint = RGB(110, 118, 132),
           icon = RGB(140, 148, 160),
           danger = RGB(240, 110, 110), line = RGB(60, 66, 78);
  HFONT font = nullptr, hint_font = nullptr;
  TitleMenuItem items[7] = {};
};
TitleMenuState g_title_menu;

COLORREF ColorFromArgb(int64_t argb) {
  return RGB((argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF);
}
int Scaled(double v) {
  return static_cast<int>(v * g_title_menu.scale + 0.5);
}

void DrawTitleMenuIcon(HDC dc, int icon, int cx, int cy, COLORREF color) {
  const int s = Scaled(6);
  HPEN pen = CreatePen(PS_SOLID, Scaled(1.6) < 1 ? 1 : Scaled(1.6), color);
  HGDIOBJ old_pen = SelectObject(dc, pen);
  HGDIOBJ old_brush = SelectObject(dc, GetStockObject(NULL_BRUSH));
  switch (icon) {
    case 0:  // 最大化：方框
      Rectangle(dc, cx - s, cy - s, cx + s, cy + s);
      break;
    case 1:  // 还原：前后两框
      Rectangle(dc, cx - s + Scaled(3), cy - s, cx + s, cy + s - Scaled(3));
      Rectangle(dc, cx - s, cy - s + Scaled(3), cx + s - Scaled(3), cy + s);
      break;
    case 2:  // 最小化：横线
      MoveToEx(dc, cx - s, cy, nullptr);
      LineTo(dc, cx + s, cy);
      break;
    case 3:  // 关闭：叉
      MoveToEx(dc, cx - s, cy - s, nullptr);
      LineTo(dc, cx + s, cy + s);
      MoveToEx(dc, cx + s, cy - s, nullptr);
      LineTo(dc, cx - s, cy + s);
      break;
    case 4:  // 退出：门框 + 向右箭头（logout；电源读起来像关机）
      MoveToEx(dc, cx + Scaled(1), cy - s, nullptr);
      LineTo(dc, cx - s, cy - s);
      LineTo(dc, cx - s, cy + s);
      LineTo(dc, cx + Scaled(1), cy + s);
      MoveToEx(dc, cx - Scaled(2), cy, nullptr);
      LineTo(dc, cx + s, cy);
      MoveToEx(dc, cx + Scaled(2), cy - Scaled(4), nullptr);
      LineTo(dc, cx + s, cy);
      LineTo(dc, cx + Scaled(2), cy + Scaled(4));
      break;
    case 5:  // 放出窗口按钮：眼睛
    case 6:  // 收起窗口按钮：眼睛+斜线
      Ellipse(dc, cx - s, cy - Scaled(4), cx + s, cy + Scaled(4));
      Ellipse(dc, cx - Scaled(2), cy - Scaled(2), cx + Scaled(2),
              cy + Scaled(2));
      if (icon == 6) {
        MoveToEx(dc, cx - s, cy + s, nullptr);
        LineTo(dc, cx + s, cy - s);
      }
      break;
    default:
      break;
  }
  SelectObject(dc, old_brush);
  SelectObject(dc, old_pen);
  DeleteObject(pen);
}

bool MeasureTitleMenuItem(MEASUREITEMSTRUCT* mis) {
  if (!g_title_menu.active || mis->CtlType != ODT_MENU) return false;
  const auto& item = g_title_menu.items[mis->itemData - 1];
  // 216 内容宽 + 左右各 6 菜单内边距（appMenuStyle padding 6）。
  mis->itemWidth = Scaled(228);
  // 首/末项多担 6 上下内边距，项高本体恒 38；分隔 11（5+1+5）。
  const bool edge = mis->itemData == 1 || mis->itemData == 7;
  mis->itemHeight = Scaled(item.icon < 0 ? 11 : (edge ? 44 : 38));
  return true;
}

bool DrawTitleMenuItem(DRAWITEMSTRUCT* dis) {
  if (!g_title_menu.active || dis->CtlType != ODT_MENU) return false;
  const auto& item = g_title_menu.items[dis->itemData - 1];
  HDC dc = dis->hDC;
  RECT rc = dis->rcItem;
  // 首/末项的 6 内边距不进内容区，悬停面与底块按 38 项高排。
  RECT content = rc;
  if (dis->itemData == 1) content.top += Scaled(6);
  if (dis->itemData == 7) content.bottom -= Scaled(6);
  HBRUSH bg_brush = CreateSolidBrush(g_title_menu.bg);
  FillRect(dc, &rc, bg_brush);
  DeleteObject(bg_brush);
  if (item.icon < 0) {
    HPEN pen = CreatePen(PS_SOLID, 1, g_title_menu.line);
    HGDIOBJ old = SelectObject(dc, pen);
    const int y = (rc.top + rc.bottom) / 2;
    MoveToEx(dc, rc.left + Scaled(14), y, nullptr);
    LineTo(dc, rc.right - Scaled(14), y);
    SelectObject(dc, old);
    DeleteObject(pen);
    return true;
  }
  if (dis->itemState & ODS_SELECTED) {
    RECT hover = content;
    InflateRect(&hover, -Scaled(6), -Scaled(2));
    HPEN pen = CreatePen(PS_SOLID, 1, g_title_menu.hover);
    HBRUSH brush = CreateSolidBrush(g_title_menu.hover);
    HGDIOBJ old_pen = SelectObject(dc, pen);
    HGDIOBJ old_brush = SelectObject(dc, brush);
    RoundRect(dc, hover.left, hover.top, hover.right, hover.bottom,
              Scaled(7), Scaled(7));
    SelectObject(dc, old_brush);
    SelectObject(dc, old_pen);
    DeleteObject(brush);
    DeleteObject(pen);
  }
  const int cy = (content.top + content.bottom) / 2;
  const int chip = Scaled(26);
  RECT chip_rc{rc.left + Scaled(14), cy - chip / 2,
               rc.left + Scaled(14) + chip, cy - chip / 2 + chip};
  {
    const COLORREF chip_color =
        item.danger ? g_title_menu.danger_chip : g_title_menu.chip;
    HPEN pen = CreatePen(PS_SOLID, 1, chip_color);
    HBRUSH brush = CreateSolidBrush(chip_color);
    HGDIOBJ old_pen = SelectObject(dc, pen);
    HGDIOBJ old_brush = SelectObject(dc, brush);
    RoundRect(dc, chip_rc.left, chip_rc.top, chip_rc.right, chip_rc.bottom,
              Scaled(7), Scaled(7));
    SelectObject(dc, old_brush);
    SelectObject(dc, old_pen);
    DeleteObject(brush);
    DeleteObject(pen);
  }
  const COLORREF ink = item.danger ? g_title_menu.danger : g_title_menu.text;
  DrawTitleMenuIcon(dc, item.icon, (chip_rc.left + chip_rc.right) / 2, cy,
                    item.danger ? g_title_menu.danger : g_title_menu.icon);
  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, ink);
  HGDIOBJ old_font = SelectObject(dc, g_title_menu.font);
  RECT text_rc{chip_rc.right + Scaled(10), content.top,
               rc.right - Scaled(14), content.bottom};
  DrawTextW(dc, item.label, -1, &text_rc,
            DT_LEFT | DT_VCENTER | DT_SINGLELINE);
  if (item.hint != nullptr) {
    SetTextColor(dc, g_title_menu.hint);
    SelectObject(dc, g_title_menu.hint_font);
    DrawTextW(dc, item.hint, -1, &text_rc,
              DT_RIGHT | DT_VCENTER | DT_SINGLELINE);
  }
  SelectObject(dc, old_font);
  return true;
}

// 系统菜单窗口（#32768）默认方角+系统边框，与浮层 12 圆角+描边
// 不是一个体系。模态循环起后由旁路线程找到本进程的菜单窗口：
// DWM 圆角+描边之外，再 SetWindowRgn 圆角区域硬裁——DWM 圆角
// 在旧系统/菜单窗口上不一定生效（2026-12-29 实测仍是方角），
// 区域裁剪不依赖 DWM，四角必圆。找不到就安静放弃，不影响功能。
struct TitleMenuDwmArgs { COLORREF line; int radius; };
struct TitleMenuFindCtx { DWORD pid; HWND menu; };
BOOL CALLBACK FindTitleMenuWindow(HWND hwnd, LPARAM param) {
  auto* ctx = reinterpret_cast<TitleMenuFindCtx*>(param);
  wchar_t cls[16] = {};
  if (GetClassNameW(hwnd, cls, 16) == 0 || lstrcmpW(cls, L"#32768") != 0) {
    return TRUE;
  }
  DWORD pid = 0;
  GetWindowThreadProcessId(hwnd, &pid);
  if (pid == ctx->pid && IsWindowVisible(hwnd)) {
    ctx->menu = hwnd;
    return FALSE;
  }
  return TRUE;
}
DWORD WINAPI TitleMenuDwmThread(LPVOID param) {
  auto* args = static_cast<TitleMenuDwmArgs*>(param);
  using DwmSetFn = HRESULT(WINAPI*)(HWND, DWORD, LPCVOID, DWORD);
  HMODULE dwm = LoadLibraryW(L"dwmapi.dll");
  auto set_attr = dwm ? reinterpret_cast<DwmSetFn>(
                            GetProcAddress(dwm, "DwmSetWindowAttribute"))
                      : nullptr;
  for (int i = 0; i < 100 && g_title_menu.active; i++) {
    TitleMenuFindCtx ctx{GetCurrentProcessId(), nullptr};
    EnumWindows(FindTitleMenuWindow, reinterpret_cast<LPARAM>(&ctx));
    if (ctx.menu != nullptr) {
      if (set_attr != nullptr) {
        const int round = 2;  // DWMWCP_ROUND
        set_attr(ctx.menu, 33, &round, sizeof(round));
        set_attr(ctx.menu, 34, &args->line, sizeof(args->line));
      }
      RECT rc{};
      if (GetWindowRect(ctx.menu, &rc)) {
        const int w = rc.right - rc.left;
        const int h = rc.bottom - rc.top;
        HRGN rgn = CreateRoundRectRgn(0, 0, w + 1, h + 1,
                                      args->radius * 2, args->radius * 2);
        // 成功后区域归系统所有，不许再 DeleteObject。
        if (rgn != nullptr && !SetWindowRgn(ctx.menu, rgn, TRUE)) {
          DeleteObject(rgn);
        }
      }
      break;
    }
    Sleep(10);
  }
  if (dwm != nullptr) FreeLibrary(dwm);
  delete args;
  return 0;
}

// 在客户区物理坐标 (x, y) 处弹原生菜单（可为负、可超出窗口），
// 返回选中的动作名；没选返回空串。模态循环期间 WM_MEASUREITEM /
// WM_DRAWITEM 回到主窗口 MessageHandler 里画。
std::string ShowTitleMenu(HWND owner, int x, int y, bool maximized,
                          bool buttons_shown) {
  auto& st = g_title_menu;
  st.scale = GetDpiForWindow(owner) / 96.0;
  if (st.scale <= 0) st.scale = 1.0;
  st.items[0] = {2001, maximized ? L"还原" : L"最大化", nullptr,
                 maximized ? 1 : 0, false};
  st.items[1] = {2002, L"最小化", nullptr, 2, false};
  st.items[2] = {0, nullptr, nullptr, -1, false};
  st.items[3] = {2005, buttons_shown ? L"收起窗口按钮" : L"放出窗口按钮",
                 L"标题两侧", buttons_shown ? 6 : 5, false};
  st.items[4] = {0, nullptr, nullptr, -1, false};
  st.items[5] = {2003, L"关闭窗口", L"收进托盘", 3, false};
  st.items[6] = {2004, L"退出应用", L"关服务与托盘", 4, true};
  st.font = CreateFontW(-Scaled(13), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                        CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                        DEFAULT_PITCH, L"Microsoft YaHei UI");
  st.hint_font = CreateFontW(-Scaled(11), 0, 0, 0, FW_NORMAL, FALSE, FALSE,
                             FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                             CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                             DEFAULT_PITCH, L"Microsoft YaHei UI");
  HMENU menu = CreatePopupMenu();
  for (int i = 0; i < 7; i++) {
    MENUITEMINFOW info{};
    info.cbSize = sizeof(info);
    info.fMask = MIIM_FTYPE | MIIM_ID | MIIM_DATA;
    info.fType = MFT_OWNERDRAW | (st.items[i].icon < 0 ? MFT_SEPARATOR : 0);
    info.wID = st.items[i].id;
    info.dwItemData = static_cast<ULONG_PTR>(i + 1);
    InsertMenuItemW(menu, static_cast<UINT>(i), TRUE, &info);
  }
  HBRUSH bg_brush = CreateSolidBrush(st.bg);
  MENUINFO menu_info{};
  menu_info.cbSize = sizeof(menu_info);
  menu_info.fMask = MIM_BACKGROUND | MIM_APPLYTOSUBMENUS | MIM_STYLE;
  menu_info.hbrBack = bg_brush;
  menu_info.dwStyle = MNS_NOCHECK;
  SetMenuInfo(menu, &menu_info);
  POINT pt{x, y};
  ClientToScreen(owner, &pt);
  st.active = true;
  {
    auto* args = new TitleMenuDwmArgs{st.line, Scaled(12)};
    HANDLE th = CreateThread(nullptr, 0, TitleMenuDwmThread, args, 0,
                             nullptr);
    if (th != nullptr) {
      CloseHandle(th);
    } else {
      delete args;
    }
  }
  SetForegroundWindow(owner);
  const UINT command = TrackPopupMenuEx(
      menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_LEFTALIGN | TPM_TOPALIGN |
                TPM_RIGHTBUTTON,
      pt.x, pt.y, owner, nullptr);
  PostMessage(owner, WM_NULL, 0, 0);
  st.active = false;
  DestroyMenu(menu);
  DeleteObject(bg_brush);
  DeleteObject(st.font);
  DeleteObject(st.hint_font);
  st.font = st.hint_font = nullptr;
  switch (command) {
    case 2001:
      return "toggleMaximize";
    case 2002:
      return "minimize";
    case 2003:
      return "close";
    case 2004:
      return "quit";
    case 2005:
      return "toggleButtons";
    default:
      return "";
  }
}
