# AI 사용량 · iPhone

ChatGPT/Codex, Claude Code, Antigravity의 **기록된 잔여 한도**를 iPhone의 홈 화면 위젯에서 봅니다. 시작할 때 임의의 숫자를 넣지 않습니다.

- 작은 위젯에는 목록 첫 지표의 한도, 중간에는 해당 지표와 오늘 차트, 큰 위젯에는 앞의 3개 지표와 오늘 차트가 표시됩니다.
- 앱의 **지표 관리**에서 추가·편집·삭제·순서 변경이 가능합니다. 각 지표에 한도 구간을 최대 두 개 선택할 수 있습니다.
- 각 원형 게이지의 바깥 링은 남은 사용량, 안쪽 링은 알려진 리셋까지 남은 시간의 비율을 나타냅니다. 5시간 구간은 5시간, 주간 구간은 7일을 기준으로 하며, 리셋 시각을 모르는 항목에는 시간 링을 표시하지 않습니다. 이 시간 표시는 공급자 재조회와 별개입니다.
- **수동 기록**은 구간별 잔여 비율과 선택적인 리셋 시각을 저장합니다. 리셋이 지나면 값을 100%로 바꾸지 않고 **미갱신**으로 표시합니다.
- 차트는 기기 현지 날짜의 00–24시, 시간별 마지막 실제 관측의 `100 − 남은 비율`입니다. 관측이 없는 시간은 채우지 않습니다. Antigravity의 서로 다른 그룹은 합산하거나 이어 붙이지 않습니다.

**학습 문서:** [요구사항에서 코드까지](docs/AI_USAGE_STUDY_GUIDE.md)

## iPhone에 설치

1. Mac에서 `AIUsage.xcodeproj`를 열고 `AIUsage` 스킴을 선택합니다. iOS 17 이상이 필요합니다.
2. 앱과 위젯 확장의 **Signing & Capabilities**에서 본인의 같은 Team을 선택합니다. 두 대상 모두 같은 App Group ID(기본값 `group.local.jongho.aiusage`)를 사용해야 합니다. 다른 ID를 등록해야 한다면 두 대상의 `SharedUI/Usage.entitlements` 및 `Sources/Core/UsageDisk.swift`의 값을 함께 바꿉니다.
   개인 서명 팀을 프로젝트 파일에 남기지 않으려면 `Config/Signing.local.xcconfig`에 `DEVELOPMENT_TEAM = YOUR_TEAM_ID`를 설정합니다. 이 파일은 Git에서 제외됩니다.
3. 본인의 iPhone을 Xcode의 실행 대상으로 선택해 Run 합니다. 설치 후 앱을 한 번 열고, 홈 화면 위젯 목록에서 **AI 사용량**을 추가합니다. 서명과 실제 기기 설치는 별도 단계입니다.

## Mac에서 읽은 사용량 반영

[공식 지원 내보내기](scripts/README.md)를 실행하고 생성된 `ai-usage.json`을 본인만 접근할 수 있는 폴더에 둡니다. 아이폰에서 **파일·폴더 연결**에 해당 폴더 또는 JSON 파일을 선택합니다. 폴더를 고르면 그 안의 `ai-usage.json`만 읽습니다. 앱을 열면 동기화된 파일을 다시 읽습니다. **새로고침** 버튼 또는 아래로 당기기는 폴더 연결일 때 Mac에 새 조회를 요청하고 아이폰에 도착한 자료를 다시 읽습니다. 단일 JSON 연결은 읽기만 합니다. 위젯은 앱이 저장한 값을 표시하므로, 화면 갱신과 iCloud 전달은 즉시 이루어지지 않을 수 있습니다.

파일을 한 번만 쓰려면 **한 번 가져오기**를 선택하세요. Mac에서 앱에 접근하거나 계정에 로그인하지 않고, 위젯은 자체적으로 공급자에 접속하지 않습니다. Claude의 상태줄에 한도 데이터가 없을 때는 앱에서 수동 기록합니다. 가져오기 파일에는 비밀번호·세션·API 키를 포함하지 마세요. 잘못된 행을 기존 값으로 덮어쓰지 않습니다.

### 파일 예시

```json
{
  "schemaVersion": 1,
  "sourceName": "사용자 제공",
  "observations": [
    {
      "targetID": "openai",
      "windowID": "fiveHour",
      "observedAt": "2026-12-16T12:00:00Z",
      "remainingPercent": 72,
      "resetAt": "2026-12-16T17:00:00Z",
      "sourceLabel": "Codex app server"
    }
  ]
}
```

- 기본 대상 ID: `openai`, `claude`, `antigravity`. 직접 추가한 대상의 ID는 지표 편집 화면에 표시됩니다.
- 구간 ID: `fiveHour`, `weekly`, `primary`. 선택하지 않은 구간은 연결 파일에서 제외하며, 일회 가져오기는 유효한 대상·구간만 받습니다.
- 실제 관측 날짜와 시간대가 있는 RFC 3339 시각을 사용하세요. 예시 날짜에 의미가 있는 것은 아닙니다.
- `resetAt`, `sourceName`, `sourceLabel`은 선택입니다. 리셋 시각은 모른다면 생략합니다. 최대 256 KiB/1,000행입니다.

## 검사

```sh
swift test
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest scripts.test_quota_export
xcodebuild -project AIUsage.xcodeproj -scheme AIUsage \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData build-for-testing
```

검증 결과: Swift의 저장·가져오기·날짜·그룹 분리 검사 6개 통과. 앱·WidgetKit 확장·UI 테스트의 Simulator 대상 빌드와 서명 없는 iPhone Release 빌드 성공. 두 Simulator 대상의 App Group 설정도 일치했습니다. 위젯은 Mac SwiftUI에서 예시 값으로 작은 대형(329×309), 대형(350×322), 중형(350×141)을 렌더링해 확인했습니다.

Xcode 필수 구성요소 갱신 후 실제 iPhone에서 앱 설치·실행과 위젯 추가를 확인했습니다. iCloud의 새 사용량 관측도 앱에서 확인했습니다. iOS 시뮬레이터 런타임과 UI 테스트 실행은 별도입니다. 이 저장소에는 실제 사용량 파일이나 로그인 정보를 포함하지 않습니다.
