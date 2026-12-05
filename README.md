# DiskSizeTracer

macOS 메뉴바 상주 앱. 전체 디스크(/)의 폴더 크기를 주기적으로 스냅샷으로 저장하고, 직전 스냅샷 대비 증감·신규·삭제 폴더를 트리로 보여준다.

## 빌드 / 실행 (Xcode 불필요, Command Line Tools만 있으면 됨)

```bash
scripts/bundle.sh             # build/DiskSizeTracer.app 생성
open build/DiskSizeTracer.app
scripts/bundle.sh --install   # /Applications 에 설치 후 실행 (로그인 시 자동 실행은 설치본에서 권장)
swift run CoreChecks          # 핵심 로직 검증(스캐너·비교·저장소)
```

## 권한
전체 디스크 접근(Full Disk Access)이 없으면 보호된 폴더를 건너뛴다. 드롭다운의 "설정 열기" → 시스템 설정 > 개인정보 보호 및 보안 > 전체 디스크 접근 권한에서 DiskSizeTracer를 켠다.
기본 ad-hoc 서명은 재빌드할 때마다 서명이 바뀌어 권한이 풀릴 수 있다. 고정 인증서로 서명하려면 `SIGN_ID="인증서 이름" scripts/bundle.sh`.

## 동작
- 확인 주기: 1시간 / 6시간 / 12시간 / 1일 / 2일 / 1주일 (설정). 1분마다, 그리고 잠자기에서 깨어날 때 다음 스캔 시각이 지났는지 확인한다.
- 크기는 항상 하위 전체를 합산(할당 크기, 하드링크 1회, 심볼릭 링크·다른 볼륨 미추적). 저장은 기록 깊이(기본 6)·최소 크기(기본 10MB) 이내 폴더만. 직전에 기록된 폴더는 작아져도 계속 기록한다.
- 클라우드(File Provider: iCloud Drive, Nextcloud, Dropbox 등)에서 아직 내려받지 않은(dataless) 폴더는 열지 않는다. 열면 서버 응답을 기다리며 무한 대기할 수 있고, 로컬 용량도 차지하지 않는다. 내려받은 부분은 정상 집계된다.
- 취소는 즉시 반영된다. 시스템 콜에서 멈춘 디렉토리 읽기가 있어도 기다리지 않고 반환한다.
- 분류: **증감**(1MB 이상 변화) / **신규**(직전 스캔 이후 생성) / **삭제**(디스크에서 사라짐) / **새로 집계**(기존 폴더가 최소 크기를 처음 넘음).
- 폴더 우클릭 → **이 폴더만 스캔**: 그 폴더만 다시 스캔해 최신 스냅샷의 해당 하위 트리를 교체한 "부분 스냅샷"을 만들고(상위 폴더·전체 합계는 변화량만큼 조정), 스캔 직전 상태와 비교해 보여준다. 주기 스캔 일정은 마지막 전체 스캔 기준이라 미뤄지지 않는다.
- 데이터: `~/Library/Application Support/DiskSizeTracer/snapshots.sqlite`

## 구조
- `Sources/DiskSizeCore` — Scanner(fts 기반 병렬 스캔), SnapshotStore(SQLite), DiffEngine
- `Sources/DiskSizeTracer` — SwiftUI MenuBarExtra 앱, 스케줄링(AppState), 권한, 설정
- `Sources/CoreChecks` — 검증 러너 (CLT 환경에서 XCTest/Swift Testing 러너를 쓸 수 없어 실행 파일로 구성)
