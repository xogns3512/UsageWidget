# UsageWidget

Codex, Claude, Gemini의 **구독 사용량 한도**를 한눈에 보는 macOS 메뉴 막대 앱 + 데스크톱 위젯입니다.

- 세션(5시간)·주간 한도의 사용률과 남은 비율, 초기화 시각
- 마지막 갱신 시각과 데이터 상태(정상 / 오래됨 / 오류 / 조회 불가) 구분 표시
- 공식 CLI가 제공하는 읽기 전용 인터페이스만 사용. 토큰·쿠키·키체인을 읽지 않고, 외부 서버로 아무것도 보내지 않음
- Xcode 없이 Command Line Tools만으로 빌드, 외부 의존성 없음

별도로 **이 Mac 사용 현황** 위젯(CPU·GPU·메모리·디스크·배터리·발열)도 들어 있습니다.

여기서 다루는 값은 구독 플랜의 사용 한도입니다. API 과금이나 크레딧 잔액과는 별개이며 표시하지 않습니다.

## 요구 사항

- macOS 14 이상, Apple Silicon 또는 Intel
- Xcode Command Line Tools (`xcode-select --install`)
- 로그인된 [Codex CLI](https://github.com/openai/codex) — Codex 한도용
- 로그인된 [Claude Code](https://code.claude.com/docs) — Claude 한도용
- 로그인된 Google Antigravity CLI(`agy`) — Gemini 한도용
- `jq`, `curl` (macOS 기본 포함) — Claude 연동 스크립트용

일부만 있어도 됩니다. 없는 쪽은 "조회 불가"로 표시됩니다.

## 빠른 시작

```sh
./scripts/build-app.sh          # build/UsageWidget.app 생성 (ad-hoc 서명)
open build/UsageWidget.app      # 메뉴 막대에 아이콘 두 개가 나타남
```

메뉴 막대에는 항목이 두 개 생깁니다. 게이지 아이콘은 구독 한도 패널, 칩 아이콘(현재 CPU %)은 이 Mac 사용 현황 패널입니다.
구독 한도 패널에서 Codex와 Gemini 값은 바로 표시됩니다.
Claude 값을 보려면 아래 [Claude 연동](#claude-연동-선택)을 한 번 설정해야 합니다.

### 위젯 추가

1. 앱을 한 번 실행합니다.
2. 바탕화면 빈 곳 우클릭 → **위젯 편집**
3. **Usage Widget**을 검색해 소형 또는 중형을 끌어다 놓습니다.

중형은 세 서비스를 나란히, 초기화 시각까지 보여 줍니다. 소형은 서비스별 남은 비율만 한 줄씩 보여 줍니다.

### Claude 연동 (선택)

Claude Code는 구독 한도를 대화형 세션의 [status line](https://code.claude.com/docs/en/statusline) 입력(`rate_limits`)으로만 제공합니다.
비대화형으로 조회하는 명령이 없으므로, status line 명령으로 이 저장소의 스크립트를 등록해야 합니다.

`~/.claude/settings.json`에 다음 항목을 추가합니다. 경로는 저장소를 받은 위치에 맞게 바꿉니다.

```json
{
  "statusLine": {
    "type": "command",
    "command": "/절대/경로/UsageWidget/scripts/claude-statusline.sh"
  }
}
```

이후 Claude Code 세션이 응답을 받을 때마다 스크립트가 실행되어:

- `rate_limits`만 골라 이 Mac의 메뉴 막대 앱(`127.0.0.1:47613`)으로 전달하고
- Claude Code 하단 상태 줄에 `모델명 · 5h 13% · 7d 2%` 형태로 현재 모델과 사용률을 출력합니다. (5h = 5시간 세션 한도, 7d = 주간 한도)

이미 다른 status line을 쓰고 있다면 덮어쓰게 되므로, 기존 스크립트 안에서 이 스크립트의 전달 부분만 호출하도록 합치세요.

## 이 Mac 사용 현황 위젯

위젯 편집 화면에서 **이 Mac 사용 현황**을 추가합니다. 메뉴 막대의 칩 아이콘 패널에도 같은 항목이 나옵니다.

| 항목 | 읽는 방법 | 비고 |
|---|---|---|
| CPU | Mach `host_processor_info` 누적 시간의 차이 | 전체 코어 기준 0–100% |
| GPU | 그래픽 드라이버가 IORegistry에 게시하는 `Device Utilization %` | 드라이버가 게시하지 않으면 "읽을 수 없음" |
| 메모리 | Mach `host_statistics64` | 활성 상태 보기와 같은 방식: 앱 메모리 + 와이어드 + 압축 |
| 디스크 | 시작 볼륨의 여유 공간 | 정리 가능한 공간을 여유로 포함 |
| 배터리 | IOKit 전원 정보 | 배터리가 없는 Mac에서는 표시 안 함 |
| 발열 | `ProcessInfo.thermalState` | 온도(℃)가 아니라 시스템이 알려 주는 단계 |

- 메뉴 막대 패널은 2초마다 측정한 순간값을 보여 줍니다.
- 위젯은 실시간이 아닙니다. 5분 간격으로 갱신을 요청하지만 시점은 macOS가 정하므로, CPU·GPU는 순간값 대신
  **최근 60초 평균**을 측정 시각과 함께 표시합니다. 10분 넘게 갱신되지 않으면 "오래됨"으로 표시됩니다.
- 측정값은 저장하지 않습니다. 메뉴 막대 앱이 꺼져 있으면 위젯은 숫자 대신 "메뉴 막대 앱 미실행"을 표시합니다.

## 데이터 출처

| 서비스 | 방법 | 갱신 |
|---|---|---|
| Codex | `codex app-server`의 JSON-RPC `account/rateLimits/read` | 앱이 60초마다 조회 |
| Gemini | Antigravity CLI의 `agy usage --json` 중 Gemini 모델 한도 | 앱이 60초마다 조회 |
| Claude 한도 | Claude Code status line 입력의 `rate_limits` | Claude Code 세션이 응답을 받을 때 |
| Claude 로그인·플랜 | `claude auth status` | 앱이 60초마다 조회 |

인증은 각 CLI가 스스로 처리합니다. 이 앱은 CLI를 실행해 결과만 읽습니다.
Codex에는 읽기 전용 요청 하나만 보내며, 이는 테스트로 고정되어 있습니다.

Gemini 값은 `agy`가 로그인한 Antigravity 계정의 Gemini 모델 한도입니다. Gemini API 과금이나 Gemini 앱의 한도가 아닙니다.
Antigravity가 함께 알려 주는 타사 모델(Claude·GPT) 한도는 표시하지 않습니다.

## 표시 상태

| 상태 | 의미 |
|---|---|
| 정상 | 최근 10분 안에 받은 실제 값 |
| 오래됨 | 마지막으로 받은 지 10분이 넘은 값. 흐리게 표시 |
| 오류 · 이전 값 | 최근 조회가 실패함. 마지막 성공 값을 오류 메시지와 함께 표시 |
| 조회 불가 | CLI가 없거나, 로그아웃 상태이거나, 받은 값이 아직 없음. 숫자를 표시하지 않음 |

그 밖의 표기:

- **서비스 응답에 없음** — 해당 한도 창을 서비스가 보내지 않음. 플랜에 따라 세션 창이나 주간 창이 없을 수 있습니다.
- **초기화 시각이 지났습니다** — 값을 받은 뒤 초기화 시각이 지나, 표시된 값이 초기화 전 값임
- **메뉴 막대 앱 미실행 · 저장된 값** — 위젯이 앱에 연결하지 못해 자체 저장분을 표시 중

실제 값이 없을 때는 예시 숫자를 채우지 않고 `—` 또는 사유를 표시합니다.

## 갱신 주기

- **메뉴 막대 패널**: Codex와 Gemini는 60초마다, Claude는 status line이 실행될 때 즉시 반영됩니다. 새로 고침 버튼으로 바로 조회할 수 있습니다.
- **데스크톱 위젯**: 실시간이 아닙니다. 값이 바뀌면 앱이 갱신을 요청하지만, 실제로 다시 그리는 시점은 macOS가 정합니다.
  연달아 보낸 요청은 처리되지 않는 것이 관찰되어, 요청은 2분 간격으로 띄워 보냅니다. 변경이 없어도 타임라인은 15분 단위로 새로 받습니다.
- 패널 아래의 **위젯이 마지막으로 값을 가져간 시각**으로 위젯이 실제로 언제 갱신됐는지 확인할 수 있습니다.

## 구조

```
Sources/
  UsageCore/              모델, CLI 호출, 파싱, 상태 판정 (Foundation만 사용)
  UsageWidgetApp/         메뉴 막대 앱 (SwiftUI MenuBarExtra) + loopback 서버
  UsageWidgetExtension/   WidgetKit 위젯 (소형·중형)
  usage-probe/            실제 조회 결과를 JSON으로 출력하는 CLI
Tests/SelfTest/           자체 테스트 실행 파일
Support/                  Info.plist, 위젯 entitlements
scripts/
  build-app.sh            앱 번들 조립 + ad-hoc 서명
  claude-statusline.sh    Claude Code status line 브리지
```

```
codex app-server ──(60초마다)──┐
agy usage --json ──────────────┤
claude auth status ────────────┤
                               ▼
Claude Code ─ statusline ─▶ 메뉴 막대 앱 ─▶ 127.0.0.1:47613 ─▶ 위젯
              (POST)        (패널 표시)       (GET)
```

위젯은 샌드박스 안에서 실행되어 CLI를 직접 부를 수 없습니다. 그래서 메뉴 막대 앱이 값을 모아
loopback 포트로 제공하고, 위젯은 그것만 읽습니다. 앱 그룹이나 공유 파일을 쓰지 않으므로
개발자 계정 없이 ad-hoc 서명으로 동작합니다.

## 개발

```sh
swift run usage-selftest    # 단위 테스트
swift run usage-probe       # 실제 조회 결과 출력 (JSON은 stdout, 요약은 stderr)
swift run usage-probe --system   # 이 Mac의 측정값 1회 출력
swift build                 # 전체 빌드
```

`swift test`는 Xcode 없이는 테스트를 실행하지 않고 끝나므로, 테스트는 일반 실행 파일로 작성했습니다.

CLI 위치를 직접 지정하려면 `USAGEWIDGET_CODEX_PATH`, `USAGEWIDGET_CLAUDE_PATH`, `USAGEWIDGET_AGY_PATH` 환경 변수를 씁니다.
기본으로는 `PATH`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`을 찾습니다.

## 보안·개인정보

- 자격 증명을 읽거나 저장하지 않습니다. 인증은 CLI가 처리합니다.
- 네트워크 통신은 `127.0.0.1` 안에서만 일어납니다. 서버는 loopback에만 바인딩됩니다.
- 주고받는 내용은 사용률, 초기화 시각, 플랜 이름뿐입니다. 계정 ID나 세션 정보는 포함하지 않습니다.
- 위젯의 권한은 샌드박스 + 네트워크 클라이언트 연결뿐입니다.
- 로컬 포트에는 인증이 없습니다. 이 Mac의 다른 프로세스가 값을 읽거나 Claude 값을 보낼 수 있습니다.
- 로그인 항목을 등록하지 않습니다. 재부팅 후에는 앱을 직접 실행해야 합니다.

## 한계

- `codex app-server`는 Codex CLI가 experimental로 표시한 인터페이스라 버전에 따라 바뀔 수 있습니다.
- Claude 값은 Claude Code 대화형 세션이 응답을 받을 때만 들어옵니다. 세션이 없으면 10분 뒤 "오래됨"이 되고,
  앱을 재시작하면 다음 수신 전까지 "조회 불가"입니다.
- Claude Code 세션이 여러 개면 각 세션이 자기가 마지막으로 응답받은 때의 값을 보냅니다. 앱은 한도 창별로 더 오래된 값
  (초기화 시각이 이르거나, 같은 창에서 사용률이 낮은 값)을 받지 않습니다.
- 앱 재시작 직후 위젯은 직전에 받은 Claude 값을 원래 수신 시각 그대로 유지합니다. 메뉴 막대 패널은 다음 수신까지 "조회 불가"입니다.
- Claude Code가 status line에 넘기는 한도는 5시간·7일 두 가지뿐입니다. 모델별 한도(예: 특정 모델 전용 주간 상한)는 표시할 수 없습니다.
- 다른 기기나 claude.ai에서 쓴 Claude 사용량은 이 Mac의 세션이 다음 응답을 받을 때 반영됩니다.
- Claude Code 문서는 `rate_limits`가 구독 플랜에서, 세션의 첫 응답 이후에만 나타난다고 설명합니다.
- 위젯은 메뉴 막대 앱이 실행 중일 때만 새 값을 받습니다.
- ad-hoc 서명이라 빌드한 Mac에서만 동작합니다. 다시 빌드하면 위젯을 다시 추가해야 할 수 있습니다.

## 문제 해결

| 증상 | 확인할 것 |
|---|---|
| Codex가 "조회 불가" | `codex login status`로 로그인 확인. CLI 위치가 특이하면 `USAGEWIDGET_CODEX_PATH` 지정 |
| Codex가 "오류" | `swift run usage-probe`로 메시지 확인. 네트워크나 Codex 서비스 상태 문제일 수 있음 |
| Gemini가 "조회 불가"·"오류" | `agy usage`를 터미널에서 직접 실행해 로그인 상태와 출력 확인 |
| Claude가 계속 "조회 불가" | `statusLine` 경로가 맞는지, 스크립트에 실행 권한이 있는지, Claude Code 세션에서 응답을 한 번 받았는지 확인 |
| 위젯이 목록에 없음 | 앱을 한 번 실행했는지 확인. `pluginkit -m -p com.apple.widgetkit-extension \| grep usagewidget` |
| 위젯이 "미실행"으로 표시 | 메뉴 막대 앱을 실행. `curl http://127.0.0.1:47613/snapshot.json`으로 응답 확인 |
| 포트 충돌 | `Sources/UsageCore/Models.swift`의 `SharedConfig.port`와 `scripts/claude-statusline.sh`의 포트를 함께 변경 |

## 제거

1. 메뉴 막대 패널(둘 중 아무 쪽)에서 **종료**
2. 바탕화면에서 위젯 제거
3. `~/.claude/settings.json`에서 `statusLine` 항목 삭제
4. 저장소 폴더 삭제
