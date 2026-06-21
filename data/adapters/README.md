# AI 작업 어댑터

이 폴더에 `.json` 파일을 저장하면 AI 작업 센터가 몇 초 안에 읽어서 상태창과 패널에 반영합니다.

각 파일은 작업 객체 하나 또는 작업 객체 배열입니다.

```json
[
  {
    "id": "unique-task-id",
    "service": "Claude",
    "project": "분기 보고서",
    "title": "보고서 초안 작성",
    "status": "running",
    "progress": 35,
    "startedAt": "2026-06-22T10:00:00+09:00",
    "updatedAt": "2026-06-22T10:05:00+09:00",
    "result": "3장 내용을 작성하고 있습니다.",
    "appUrl": "",
    "appPath": "",
    "url": "",
    "allowWebFallback": false,
    "approvalRequired": false,
    "approvalMessage": "",
    "approveUrl": "",
    "rejectUrl": ""
  }
]
```

## 상태값

- `running`: 실행 중
- `waiting`: 사용자 승인 또는 입력 대기
- `completed`: 완료
- `failed`: 실패

## 데스크톱 앱 연동

Chrome으로 열리지 않게 하려면 `url` 대신 `appUrl` 또는 `appPath`를 사용하세요.

- `appUrl`: `chatgpt://` 같은 앱 전용 URL 프로토콜
- `appPath`: 실행 파일 경로
- `url`: 웹 fallback URL
- `allowWebFallback`: `true`일 때만 `url`을 엽니다

## 승인 작업

`waiting` 또는 `approvalRequired: true`인 작업은 패널 상단에 우선 표시됩니다. `approveUrl`/`rejectUrl`이 있으면 버튼 클릭 시 해당 대상이 열리고, 없으면 로컬 JSON 상태를 직접 갱신합니다.
