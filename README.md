# AI 작업 센터

여러 AI와 Codex 채팅의 진행 상태를 Windows 작업표시줄에서 확인하는 로컬 관리 앱입니다.

## 실행 및 설치

```powershell
powershell -ExecutionPolicy Bypass -File .\Install.ps1
```

설치 후 Windows 로그인 시 자동 실행됩니다.

## 주요 기능

- 작업표시줄 왼쪽 구석에 작은 AI 상태 버튼 표시
- 버튼 클릭 시 작업 목록이 위쪽 팝업으로 펼쳐짐
- 팝업 안에서 토큰 누적 사용량, 한도 비율, 최근 사용량 표시
- 여러 Codex 채팅과 프로젝트를 카드로 동시에 표시
- 실행, 승인 필요, 완료, 오류 상태와 Windows 알림 제공
- AI·프로젝트·상태별 필터와 검색
- 카드 클릭 시 Chrome 대신 데스크톱 앱 우선 실행

## Codex 연동

기본적으로 `%USERPROFILE%\.codex`의 최근 세션을 읽습니다. 표시할 채팅 수는
`data/settings.json`의 `codexRecentThreadCount`에서 바꿀 수 있습니다.

## 데스크톱 앱 연결

각 어댑터에 앱 프로토콜 또는 실행 파일 경로를 지정할 수 있습니다.

```json
{
  "appUrl": "chatgpt://",
  "appPath": "C:\\Path\\To\\App.exe",
  "url": "",
  "allowWebFallback": false
}
```

앱 프로토콜이 등록되어 있지 않으면 `appPath`를 지정하세요. 웹 fallback은 기본적으로 꺼져 있습니다.

## 주요 설정

- `widgetWidth`: 왼쪽 소형 상태 버튼 너비
- `dockInsideTaskbar`: 상태 버튼을 작업표시줄 안쪽에 배치
- `preferDesktopApps`: 데스크톱 앱 우선 실행
- `webFallbackEnabled`: 앱 실행 실패 시 웹 URL 허용 여부
- `codexIntegrationEnabled`: Codex 로컬 세션 자동 읽기
- `codexRecentThreadCount`: 표시할 최근 Codex 채팅 수
- `codexSessionRoot`: Codex 세션 루트 경로

## 제거

```powershell
powershell -ExecutionPolicy Bypass -File .\Uninstall.ps1
```
