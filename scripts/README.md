# Mac에서 공식 구독 한도 읽기

Mac 터미널에서 프로젝트 폴더의 `python3 scripts/quota_export.py`를 실행하면 `exports/ai-usage.json`에 필요한 한도 숫자와 시각만 저장한다. 내보내기 파일은 Git에서 제외되고 기본 권한은 600이다. 로그인 정보, 토큰·대화·세션·비용 기록은 출력하거나 위젯으로 전달하지 않는다. 로그인이 필요한 경우 이 도구는 대신 로그인하지 않는다.

- **OpenAI**: 기존 Codex 세션에서 [공식 App Server](https://learn.chatgpt.com/docs/app-server)의 `account/rateLimits/read`로 5시간과 주간 잔여량을 확인한다. 별도 OpenAI API 키나 API 요금 자료를 사용하지 않는다. 적용 계정의 공유 범위는 [OpenAI 안내](https://help.openai.com/en/articles/20001625-understanding-chatgpt-and-codex-shared-usage-limits)를 따른다.
- **Antigravity**: [공식 `agy usage --json`](https://antigravity.google/docs/cli/commands/usage/)의 `Gemini Models` 그룹이 기본이다. 다른 그룹은 실행 시 `--antigravity-group 'Claude and GPT models'`로 선택한다. 그룹별 잔여량을 평균하거나 합치지 않는다. 응답에 없는 리셋 시각을 만들어 넣지 않는다.
- **Claude Code**: [공식 상태줄](https://code.claude.com/docs/en/statusline#rate-limit-usage)의 `rate_limits` 값이 세션에서 제공될 때만 가져온다. 기존 상태줄을 자동으로 덮어쓰지 않는다. 선택적으로 상태줄 명령에서 절대 경로로 `python3 /path/to/ai-usage-widget/scripts/quota_export.py --capture-claude`를 실행하거나, 기존 상태줄 스크립트가 입력 JSON을 이 도구로도 전달하게 설정할 수 있다. 상태줄 데이터가 없을 때는 앱에서 수동 입력한다. 여기에 표시하는 값은 Claude Code의 컨텍스트 창 사용률이 아니다.

- **Gemini Apps**: [Gemini의 Settings → Usage Limits](https://support.google.com/gemini/answer/16275805?hl=en)에서 표시한 현재·주간 사용률을 별도로 확인한다. `--capture-gemini-ui`는 직접 확인한 화면의 JSON 스냅숏만 저장하며 Google에 접속하지 않는다. 다음 내보내기에서 별도 ID `gemini`로 합쳐지고 Antigravity의 Gemini 모델 한도는 그대로 유지한다. 이후 자동 조회를 의미하지 않으며, 리셋 이후 새 관측이 없으면 기존값은 미갱신이다.

## 아이폰으로 전달

일회성으로 파일을 옮겨 앱에서 가져오거나, Mac과 아이폰에서 접근할 수 있는 본인만의 파일 폴더를 한 번 연결할 수 있다. 공유 폴더나 공개 링크는 필요하지 않다. 예를 들어 본인의 iCloud Drive에 만들어 둔 폴더를 사용한다면 그 폴더 안의 **ai-usage.json**을 앱에서 선택한다.

Mac에서 주기적으로 파일을 갱신하려면, 본인이 선택한 기존 폴더 안 파일로 `python3 scripts/quota_export.py --output '/절대/경로/ai-usage.json' --every 1800`을 터미널에서 실행한다. 백그라운드 서비스나 클라우드 전송은 기본 설치되지 않는다. Mac을 끄거나 업스트림 조회가 실패하면 새로운 값을 만들어 내지 않는다. 아이폰 위젯은 iOS 갱신 일정에 따르며, 즉시 재조회가 필요하면 앱을 연다.

## Mac에 즉시 새로고침 요청

아이폰의 **새로고침** 버튼 또는 아래로 당기기는 iCloud Drive의 **AI Usage 폴더 연결**을 사용한다. 앱이 폴더에 고정된 요청 JSON을 쓰면 Mac의 `local.jongho.ai-usage-refresh-requests` 작업이 기존 `local.jongho.ai-usage-refresh` 작업만 시작한다. 이 요청은 임의 명령, URL, 자격 증명 또는 파일 경로를 전달하지 않는다. 기존 자동 조회 주기는 30분이고, 요청 감지에는 30초 간격의 확인이 함께 동작한다. Mac이 꺼져 있거나 iCloud 전송이 지연되면 즉시 응답하지 않을 수 있다. Claude Code는 지원 상태줄이 마지막으로 생성한 관측을 사용하며, 이 버튼으로 Claude Code 세션을 시작하지 않는다.

단일 JSON 파일을 연결하면 새로고침은 읽기만 한다. Mac 수신기만 끄려면 `launchctl bootout "gui/$(id -u)/local.jongho.ai-usage-refresh-requests"`를 실행한다. 기존 30분 작업은 그대로 유지된다.

잠깐의 iCloud 파일 읽기·쓰기 오류는 최대 두 번 재시도합니다. 접근 거부와 관련 없는 파일 형식은 덮어쓰지 않습니다. 새 관측이 없다면 기존 iCloud 파일을 다시 쓰지 않으므로, 파일 수정 시각만 바뀌어 새 값처럼 보이지 않습니다. 기기에서 막힌 곳을 확인할 때는 로컬의 AI Usage Widget 지원 폴더에 있는 작은 진단 로그를 참고합니다. 로그에는 단계·오류 종류·오류 번호만 들어가며 사용량 숫자나 인증 정보는 저장하지 않습니다.

검사: `python3 -B -m unittest scripts.test_quota_export scripts.test_quota_refresh_request -v`.
