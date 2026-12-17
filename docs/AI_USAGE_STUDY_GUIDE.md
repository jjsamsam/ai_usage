# AI Usage: 요구사항에서 코드까지

**2026년 12월 17일 현재 앱을 기준으로 정리한 학습 가이드**

이 앱은 AI 모델을 실행하거나 사용량을 직접 계산하지 않는다. **공급자가 보여준 잔여 한도를 Mac에서 읽고, 아이폰 앱이 저장한 관측치를 위젯으로 보여준다.** 이 한 문장이 요구사항, 데이터 구조, 화면 갱신 방식을 연결한다.

Swift를 처음 읽는다면 **§2 구조 → §4 Refresh 왕복 → §5 링 계산 → §7 실습** 순서가 좋다. Python 코드에 익숙하다면 §4의 Mac 쪽부터 읽고, 같은 요청을 보내는 Swift 코드로 거슬러 올라가도 된다.

## 1. 요구사항: 사용자에게 무엇을 보장하는가?

| ID | 요구사항 | 확인 방법과 구현 위치 |
|---|---|---|
| R1 | 공급자·모델 항목을 추가·수정·삭제·정렬한다. 항목당 한도 구간은 1~2개다. | **Manage Providers**에서 순서를 바꾸면 재실행해도 유지된다. `App/ManageTargets.swift`, `UsageState`. |
| R2 | 공급자별로 잔여율, 관측 시각, 알려진 리셋 시각을 표시한다. 값이 없다면 빈칸으로 남긴다. | **Manual Entry**로 기록하거나 JSON을 연결한다. 리셋 시간이 지나도 100%를 만들어 넣지 않는다. `App/ManualEntry.swift`, `SharedUI/DashboardViews.swift`. |
| R3 | 아이폰 홈 화면에서 빠르게 읽을 수 있다. | 작은·중간 위젯은 목록 첫 항목, 큰 위젯은 앞 세 항목을 표시한다. 기본 네 번째인 Gemini도 순서를 올리면 큰 위젯에 나온다. `Widget/AIUsageWidget.swift`. |
| R4 | **Refresh** 버튼과 화면을 아래로 당기는 동작의 결과가 같다. | 폴더 연결 상태에서는 Mac에 요청한 뒤 새 파일을 확인한다. 단일 파일 연결은 읽기만 한다. `App/AIUsageApp.swift`, `App/UsageModel.swift`, `scripts/quota_refresh_request.py`. |
| R5 | 플랫폼과 측정 단위를 섞지 않는다. | Gemini Apps와 Antigravity의 Gemini 모델은 별도 항목이다. Antigravity의 서로 다른 모델 그룹도 한 그래프에 이어 붙이지 않는다. `scripts/quota_export.py`, `UsageState.latest`, `UsageChart.points`. |
| R6 | 남은 **사용량**과 남은 **시간**을 한눈에 구분한다. | 바깥 링과 가운데 숫자는 잔여 사용량, 얇은 안쪽 링은 리셋까지 남은 시간 비율이다. 리셋 시각을 모르면 안쪽 링은 없다. `LimitWindow.resetTimeRemainingFraction`, `UsageRing`. |

**보장하지 않는 것:** 앱을 닫아둔 채 항상 최신 값이 들어오는 것, Mac이 꺼져 있어도 새 한도를 읽는 것, 모든 공급자가 실시간 조회를 제공하는 것은 요구사항이 아니다. 데이터가 늦거나 없으면 **어디서 멈췄는지 구분하고, 확인된 마지막 값을 보존**하는 것이 더 중요하다.

## 2. 설계: 왜 Mac, 아이폰 앱, 위젯을 나눴나?

~~~text
공급자의 공식 조회 경로
    │  잔여율 + 관측 시각 + 리셋 시각(있는 경우)
    ▼
Mac: Python 수집기 ──→ 개인 iCloud Drive: ai-usage.json
                               │
                               │ 아이폰 앱이 연결한 파일을 읽음
                               ▼
                        iPhone: SwiftUI 앱
                               │ 검증 후 공유 저장소에 저장
                               ▼
                        App Group 로컬 저장소
                               │ 저장된 자료만 읽음
                               ▼
                        WidgetKit 홈 화면 위젯
~~~

| 설계 결정 | 이유 | 대가 |
|---|---|---|
| 공급자 조회는 Mac에서 한다 | Mac에는 이미 로그인된 공식 도구가 있다. 아이폰 앱에는 공급자 로그인 정보나 토큰을 넣지 않는다. | Mac이 꺼지면 공급자 조회도 멈춘다. |
| 기기 간에는 iCloud JSON을 쓴다 | 앱과 Mac이 같은 형태의 작은 파일을 교환한다. 공개 서버나 포트가 필요하지 않다. | 쓰기 성공과 아이폰 도착은 서로 다른 사건이다. 도착 순서와 시각을 보장하지 않는다. |
| 아이폰 앱과 위젯은 App Group을 쓴다 | 앱과 위젯은 별도 실행 단위다. App Group은 같은 개발 팀으로 서명된 두 대상이 로컬 파일을 공유할 수 있게 한다. | 두 대상의 서명·App Group 설정이 일치해야 한다. 위젯은 iCloud를 직접 읽지 않는다. |
| 마지막 값과 “지금 값”을 구분한다 | 접근이 끊겨도 데이터가 사라지거나 임의의 숫자로 바뀌지 않는다. | 상태를 볼 때 잔여율과 `Last checked` 시각을 함께 확인해야 한다. |
| Python·Swift·SwiftUI의 역할을 분리한다 | Python은 읽기와 변환, Swift 코어는 검증과 계산, SwiftUI는 표현을 맡는다. 같은 계산을 앱과 위젯에서 중복 구현하지 않는다. | 값이 바뀌지 않는 문제는 어느 단계의 문제인지 먼저 나눠 봐야 한다. |

파이썬에 비유하면 `UsageTarget`과 `ObservationDraft`는 타입을 붙인 `dataclass`, `UsageModel`은 파일 갱신과 화면 상태를 조정하는 객체다. **SwiftUI의 View는 그 상태를 받아 화면을 다시 그리는 쪽**이다.

### 공급자별 수집 경로

| 표시 이름 | 정확히 무엇을 읽는가? | 최신 값이 생기는 조건 |
|---|---|---|
| OpenAI | 로그인된 Codex App Server의 `account/rateLimits/read`에서 5시간·주간 한도를 읽는다. 일반 API 비용 통계나 대화별 토큰 합계가 아니다. | Mac의 30분 작업 또는 아이폰 발 새로고침 요청. |
| Antigravity | 공식 `agy usage --json`의 한 모델 그룹을 읽는다. 기본은 `Gemini Models`이다. | 위와 같다. 모델 그룹은 평균 내거나 합치지 않는다. |
| Claude Code | 공식 상태줄이 전달하는 `rate_limits`만 읽는다. 컨텍스트 창 사용률은 구독 잔여율이 아니다. | Claude Code 사용 중 상태줄에서 실제 값이 제공되어야 한다. Refresh가 새 Claude 세션을 시작하지 않는다. |
| Gemini | Gemini 앱의 **Settings → Usage Limits**에 표시된 현재·주간 사용률을 기록한다. **Antigravity의 Gemini Models 한도와 별개**다. | 정기 화면 조회 또는 별도 즉시 화면 조회로 새 관측이 생긴다. 일반 Refresh는 이미 수집된 Gemini 기록을 가져오지만 조회 화면을 직접 실행하지 않는다. |

Gemini에는 별도의 화면 조회 일정이 있다. Mac과 로그인된 공식 화면이 접근 가능할 때만 값을 기록한다. **기본 30분 내보내기 작업과는 다르다.** Gemini 공식 화면에서 확인한 기록에는 화면 데이터의 출처가 남고, 영어 UI에는 스냅숏으로 표시된다.

## 3. 구현: 데이터가 가진 의미부터 읽기

`UsageTarget`은 “무엇을 관찰할지” 정한다. `ObservationDraft`는 “그 항목이 한 시점에 어떤 상태였는지” 담는다. 표시 이름인 `Gemini`를 편집하더라도, 기록이 연결되는 기준은 `gemini`라는 ID다. 핵심 필드는 다음과 같다.

~~~json
{
  "schemaVersion": 1,
  "observations": [
    {
      "targetID": "openai",
      "windowID": "fiveHour",
      "observedAt": "2026-01-03T10:00:00Z",
      "remainingPercent": 72,
      "resetAt": "2026-01-03T12:00:00Z",
      "sourceLabel": "Example"
    }
  ]
}
~~~

위 JSON은 **설명용 예시**다. `observedAt`은 공급자 화면 또는 공식 도구에서 값을 **관측한 시각**, `resetAt`은 공급자가 알려준 **리셋 예정 시각**이다. 둘은 다르며 `resetAt`은 생략할 수 있다. 날짜는 시간대가 명시된 RFC 3339 형식을 쓴다. `Z`는 UTC다.

- **Swift**: `UsageDisk.parseImport`가 파일 크기(최대 256 KiB)와 형식 버전을 확인한다. `UsageState.insert`가 한 번에 최대 1,000개 관측, 등록된 항목·구간, 0~100% 범위, 날짜와 중복을 검사한다. 키는 **항목 ID + 구간 + 관측 시각**이다. 같은 값은 재수입해도 중복되지 않지만, 같은 키에 서로 다른 값이 들어오면 조용히 덮어쓰지 않는다.
- **Python**: `parse_openai`, `parse_agy`, `parse_claude`, `parse_gemini_ui`가 각 형식을 통일한다. `normalized`가 최근 48시간 기준으로 내보낼 이력을 다듬고, `atomic`이 임시 파일을 완성한 다음 교체한다. 절반만 쓰인 JSON을 읽지 않도록 하는 방식이다.
- **저장 범위**: iCloud 파일은 전달용이다. 아이폰은 읽어들인 관측을 자체 공유 저장소에 별도로 저장한다. 이 저장소는 보통 최근 30일 이력과 각 창의 마지막 값을 유지하되 전체 관측 상한도 적용한다. iCloud 원본을 볼 수 없다고 아이폰의 지난 기록까지 즉시 지우지 않는다.
- **업데이트 호환성**: 예전 설치에는 Gemini가 없으므로 앱이 처음 새 버전을 열 때 기본 항목을 한 번 추가한다. 기존 순서·관측을 옮겨 쓰고, 이미 Gemini가 있거나 목록이 가득 찼으면 변경하지 않는다. 사용자가 이후 삭제한 항목을 매번 되살리지 않는다.

## 4. 구현: Refresh를 눌러서 결과가 오기까지

### 한 단계씩 코드를 따라가기

1. **아이폰 버튼·제스처**: `App/AIUsageApp.swift`에서 버튼과 `.refreshable`은 모두 `model.requestRefresh()`를 호출한다. 여기서 다른 함수 두 개를 만든다면 동작이 쉽게 어긋날 수 있다.
2. **요청 만들기**: `App/UsageModel.swift`는 진행 중인 요청이 있으면 새 요청을 만들지 않는다. 선택된 폴더에 `ai-usage-refresh-request.json`을 쓴다. 이 파일에는 버전, 무작위 요청 ID, 요청 시각만 있다. 단일 파일 연결에는 이 권한이 없으므로 파일만 읽는다.
3. **Mac에서 처리**: `scripts/quota_refresh_request.py`가 요청 형식을 엄격하게 확인하고, 이미 처리했거나 너무 오래된 요청을 건너뛴다. Mac은 요청에 적힌 임의 명령을 실행하지 않는다. **이미 설치된 한도 조회 작업만** 시작한다. 이 감시 작업은 파일 변화와 30초 간격의 보조 확인을 이용한다.
4. **두 파일을 돌려보내기**: 기존 수집 작업이 새 관측을 `ai-usage.json`에 저장한다. 감시 작업은 별도의 `ai-usage-refresh-result.json`에 동일한 요청 ID와 `updated`, `partial`, `no_fresh_data` 중 하나를 남긴다. 이 답은 이번 요청에서 확인한 OpenAI·Antigravity 상태를 뜻하지, 모든 플랫폼이 새 조회에 성공했다는 뜻은 아니다.
5. **아이폰에서 결과 확인**: 앱이 열려 있는 동안 `UsageImportFile.poll`이 약 3초 간격으로 파일과 답을 다시 확인한다. **같은 요청 ID의 답 + 요청 이후 관측**이 있어야 새 값을 확인했다고 표시한다. 답이 먼저 와도 데이터 파일을 기다린다. 약 2분 안에 확인하지 못하면 기존 사용량을 남기고 시간 초과를 알린다.
6. **위젯에 전달**: `UsageModel.persist`가 App Group에 저장한 뒤 `WidgetCenter.shared.reloadTimelines`을 요청한다. 그 요청을 실제 홈 화면에 언제 반영할지는 iOS가 정한다.

### 문제를 찾을 때: 시각 세 개를 비교한다

| 시각 또는 상태 | 어떻게 읽어야 하는가? |
|---|---|
| 앱의 **Last file read** | 아이폰이 파일을 마지막으로 읽은 시각. 새 관측이 있다는 뜻은 아니다. |
| 앱의 **Last checked** 또는 위젯의 **Updated** | 화면에 반영할 수 있는 마지막 관측 시각. 화면이 실제로 다시 그려진 시각이 아니다. |
| 링 아래의 **Resets** | 공급자가 알려준 리셋 예정 시각. 그 시각에 자동으로 100%라고 단정하지 않는다. |
| **Waiting for your Mac…** | 새 조회나 iCloud 왕복이 끝나지 않았다. Mac에서 저장했어도 아이폰의 Files에 변경이 아직 도착하지 않았을 수 있다. |

머리글의 최근 관측은 **전체 기록 중 가장 최근 값**이다. OpenAI가 방금 갱신됐다고 Gemini도 함께 갱신됐다는 뜻은 아니다. 각 공급자의 출처와 리셋 상태를 따로 본다.

예를 들어 **Last file read = 10:07**, **Last checked = 10:00**이면, 앱이 10:07에 읽은 파일에 10:00보다 새 관측이 없었을 수 있다. 먼저 Mac 파일의 수정 시각과 아이폰 **Files → iCloud Drive → AI Usage**의 파일 수정 시각을 비교한다. 출처→Mac→iCloud→앱→위젯 순서로 확인하면 원인을 한 단계씩 좁힐 수 있다.

## 5. 두 개의 링과 오늘의 그래프는 서로 다른 값이다

같은 예시에서 현재 시각을 **11:00**이라고 하자. 잔여율은 72%, 리셋은 12:00, 창은 5시간이다.

| 화면 | 표시값 | 계산 |
|---|---:|---|
| 바깥 링과 가운데 숫자 | **72%** | 공급자가 알려준 잔여율. |
| 안쪽 시간 링 | **20%** | 리셋까지 남은 1시간 ÷ 5시간. 주간 창은 7일을 기준으로 한다. |
| 오늘 그래프의 10시 점 | **28%** | 그 시간대의 마지막 관측을 사용률로 변환: 100 − 72. |

`LimitWindow.resetTimeRemainingFraction`은 **(리셋 시각 − 현재 시각) ÷ 구간 길이**를 0~1로 제한한다. 리셋 시각을 모르는 항목이나 길이가 정해지지 않은 `primary`에는 안쪽 링을 그리지 않는다. 리셋이 지나면 시간은 0이지만, 바깥 링은 실제 다음 값이 오기 전까지 마지막 관측 그대로다.

위젯의 `ReadingTimeline`은 같은 사용량 자료를 재사용해 10분·20분 뒤의 시간 링 화면을 미리 준비할 수 있다. 일반 새 화면 요청은 30분 뒤, 더 빠른 리셋, 자정 중 먼저 오는 시점을 기준으로 한다. **시간 링이 줄어드는 것과 공급자에게 새 사용량을 조회하는 것은 별개**다. 또 그래프에는 오늘의 시간대별 마지막 관측만 있으므로, 값이 없는 시간대를 보간해서 채우지 않는다.

## 6. 코드 지도와 검증

| 먼저 열 파일 | 찾아볼 이름 | 보고 나면 이해할 것 |
|---|---|---|
| [App/AIUsageApp.swift](../App/AIUsageApp.swift) | `UsageHome`, `.refreshable`, `Refresh` | UI가 입력을 모델에 전달하는 방식. |
| [App/UsageModel.swift](../App/UsageModel.swift) | `requestRefresh`, `beginRefresh`, `persist` | 비동기 대기, 파일 읽기, 저장, 위젯에 알리기. |
| [scripts/quota_export.py](../scripts/quota_export.py) | `parse_openai`, `parse_gemini_ui`, `run`, `atomic` | 공급자마다 다른 자료를 동일한 관측 형태로 바꾸는 방법. |
| [scripts/quota_refresh_request.py](../scripts/quota_refresh_request.py) | `parse_request`, `service`, `fresh_windows` | 요청의 유효성, 중복 억제, 응답 만들기. |
| [Sources/Core/UsageTypes.swift](../Sources/Core/UsageTypes.swift) · [UsageDisk.swift](../Sources/Core/UsageDisk.swift) | `ObservationDraft`, `insert`, `UsageRefreshProgress.assess`, `resetTimeRemainingFraction` | 데이터가 유효한지, 화면에 어떤 상태를 표시할지 판단하는 순수 로직. |
| [SharedUI/DashboardViews.swift](../SharedUI/DashboardViews.swift) · [Widget/AIUsageWidget.swift](../Widget/AIUsageWidget.swift) | `UsageRing`, `TodayChart`, `ReadingTimeline` | 계산된 값을 앱과 위젯에서 같은 모양으로 표시하는 방법. |

**재현 가능한 검사**: 프로젝트 폴더에서 아래 명령은 실제 공급자에 요청을 보내거나 개인 사용량을 바꾸지 않는다.

~~~sh
swift test
python3 -B -m unittest scripts.test_quota_export scripts.test_quota_refresh_request
~~~

이 버전에서 확인한 결과는 **Swift 13개, Python 14개 통과**다. 테스트에는 중복 관측 처리, Antigravity 그룹 분리, Gemini 앱 이관 시 기존 기록 보존, 응답과 사용량 파일의 도착 순서, 리셋 시간 계산을 포함한다. 작은·중간·큰 위젯은 예시 데이터로 렌더링해 확인했다. 별도로 실제 아이폰의 설치·앱 실행, iCloud 새 관측 수신, 아이폰이 보낸 요청에 대한 Mac의 응답을 확인했다. **홈 화면의 모든 표시 상태가 자동 UI 테스트로 검증됐다는 뜻은 아니다.**

**직접 수정한 앱을 아이폰에 올리는 순서:** `AIUsage.xcodeproj`에서 앱과 위젯에 같은 서명 팀을 지정한다. 개발자 모드를 켠 아이폰을 Xcode 실행 대상으로 선택해 Run 한다. 시뮬레이터나 Swift 테스트가 통과했다고 해서 실기기 서명과 설치까지 통과한 것은 아니다. 개인 테스트에는 Xcode의 Personal Team을 사용할 수 있다.

## 7. 따라 해 보는 실습

1. **Python 테스트부터 읽기**: `scripts/test_quota_export.py`의 OpenAI 예시에서 `usedPercent`가 29이면 왜 `remainingPercent`가 71인지 찾는다. 같은 파일의 Gemini 테스트에서 왜 Gemini와 Antigravity가 각각 남는지도 확인한다.
2. **Swift 계산 한 줄 찾기**: `resetTimeRemainingFraction`에서 리셋 1시간 전과 1분 후를 각각 넣으면 얼마인지 손으로 계산한다. 관련 테스트에서 답을 확인한다. 마지막 사용량이 왜 이 함수의 입력에 없는지가 핵심이다.
3. **버튼에서 코드를 거슬러 올라가기**: `.refreshable` → `requestRefresh` → `sendRequest`까지 따라간다. 그다음 Python `service`에서 같은 ID를 찾아서, 응답이 다른 ID일 때 Swift가 왜 기다리는지 설명해 본다.
4. **실제로 눌러 보기**: AI Usage에서 아래로 한 번 당긴 뒤 `Last file read`와 `Last checked`를 비교한다. 두 시각이 다르면 먼저 **버그가 아니라 서로 다른 사건을 표시하는 것인지** 확인한다.

이 앱에서 가져갈 설계 원칙은 하나다. **측정값, 측정한 시각, 화면에 도착한 시각을 서로 구분하면, 기능도 테스트도 훨씬 명확해진다.**


### 공식 문서 더 읽기

- [Apple: 위젯을 업데이트하는 방법](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date/) · [Apple: 실기기 실행과 서명](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)
- [Codex App Server](https://learn.chatgpt.com/docs/app-server) · [Claude Code 상태줄 한도](https://code.claude.com/docs/en/statusline#rate-limit-usage)
- [Antigravity 사용량 명령](https://antigravity.google/docs/cli/commands/usage/) · [Gemini Apps 한도 화면](https://support.google.com/gemini/answer/16275805?hl=en)
