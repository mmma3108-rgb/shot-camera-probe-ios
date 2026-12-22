# Shot Camera Probe — 샷 영상 검증 v0.2.0

골퍼 후면에서 찍은 타격 전후 영상을 저장하고, 영상에 나타나는 공 이동 후보를 확인하는 iOS 18 이상 앱입니다. 기존 고속 입력 검사는 `입력 검사` 탭에 있습니다.

## 샷 영상 사용법

1. `샷 영상`에서 `1080p · 240`, `1080p · 120`, `4K · 120` 중 하나를 선택합니다. 후면 주 카메라를 사용하며 지원하지 않는 조합은 오류로 표시합니다. 실제 전달·저장 fps는 따로 확인합니다.
2. 골퍼 뒤에 카메라를 고정하고 공, 클럽, 날아갈 공간이 보이도록 맞춥니다. `샷 촬영 시작`을 누른 뒤 한 번 스윙하고 `촬영 끝내고 저장`을 누릅니다. 최대 12초 후 자동 저장합니다. 마이크는 사용하지 않습니다.
3. 타격 전 공이 보이는 프레임으로 이동하고 공 중심을 한 번 터치합니다. 화면을 최대 6배 확대하고 밀어서 작은 공을 선택할 수 있습니다. 주황 원 크기를 공 테두리에 맞춥니다.
4. `공 이동 분석`을 누르면 선택한 프레임부터 최대 8초를 순서대로 분석합니다. 공 위치를 프레임마다 입력하지 않습니다. `느리게 보기`, `±1 프레임`, `공 출발 후보로 이동`으로 원본과 비교합니다.
5. `사진에서 영상` 또는 `파일에서 영상`으로 기존 샷 영상도 사용할 수 있습니다. 앱에 영상을 복사합니다. 2분 이하의 영상을 열어 필요한 구간을 선택해 분석합니다.
6. 원본 MOV/MP4, 촬영 통계 `.capture.json`, 분석 `.analysis.json`은 `파일 앱 / 나의 iPhone / Shot Camera Probe / ShotClips`에 보관합니다. 원본과 분석을 공유할 수 있으며 영상을 다시 열면 저장된 분석을 복원합니다.

## 샷 검출 결과의 의미

- 민트색 점은 밝기 변화, 주변 대비, 크기, 연속 이동 조건을 통과한 **공 이동 후보**입니다. 학습된 공/클럽 분류 모델은 없습니다. 비슷한 작은 밝은 물체도 통과할 수 있습니다.
- 공이 초기 위치에서 사라지고 이동 후보가 연속 3프레임 이상 나타나면 `공 출발 후보`를 표시합니다. 클럽과 공의 물리적 접촉을 확정한 시점은 아닙니다. 접촉 장면은 원본 프레임에서 확인합니다.
- 공을 놓치거나 후보가 모호해지거나 화면이 크게 움직이면 표시를 중단합니다. 누락 프레임을 보간하거나 화면 밖 비행을 그리지 않습니다.
- 원본은 선택한 해상도로 저장합니다. 후처리 검출은 긴 변 최대 1920픽셀에서 수행합니다. 4K 원본의 1~2픽셀짜리 공까지 검출한다는 의미는 아닙니다.
- 촬영 중에는 검출을 쉬고 저장에 집중하며 검출은 촬영 후 기기에서 수행합니다. 실시간 속도·방향각·발사각 측정, 클럽 헤드 인식, 딥러닝 학습은 이번 버전에 포함하지 않습니다.
- 영상은 앱에 저장하며 자동 업로드하지 않습니다. 고속 인코더가 받지 못한 프레임 수와 카메라가 보고한 누락을 구분해 저장합니다.
- 실제 iPhone 17 Pro 타격 영상에서의 검출 정확도와 모드별 저장 성능은 실기 검증이 필요합니다. 이전 버전에서 사용자가 확인한 실제 수신 240fps와 새 촬영·검출 기능의 성능은 구분합니다.

## 기존 입력 검사

후면 주 카메라의 실제 프레임 전달, 정지 공 후보 인식, 노출 요청을 검증하는 iOS 네이티브 앱입니다. iOS 18 이상을 대상으로 합니다. 볼 속도·클럽 속도·발사각을 측정하거나 학습하는 완성 앱은 아닙니다.

## 첫 검사

타격할 필요 없이 밝은 곳에 상·하·좌·우 메모와 정지한 공을 두고 검사합니다.

1. 앱을 열고 카메라 권한을 허용합니다.
2. `영상 방향 90° 회전`으로 메모의 방향을 맞춥니다. 설정은 재실행 후에도 유지됩니다.
3. 공 인식은 끈 채로 `120fps` → `현재 설정으로 5초 검사 · 저장`을 실행합니다. 다음에 `240fps`를 검사합니다. 지원하지 않는 모드는 오류로 표시하고 낮은 fps로 바꾸지 않습니다.
4. 같은 장면에서 `정지 공 후보 인식`을 켜고 검사를 반복합니다. 흰 원은 후보, 민트색 원은 0.4초 이상 유지된 후보입니다. 실제 공이 맞는지는 별도로 확인해야 합니다. 비슷한 흰 원형 물체도 통과할 수 있습니다.
5. `짧은 노출 요청`은 약 1/2000초를 지원 범위로 제한해 요청합니다. 밝기는 ISO를 고정하므로 어두워질 수 있습니다. 실제 장치 노출 표시를 확인합니다.
6. 누적 목록에서 JSON 보고서를 공유하거나 파일 앱의 `나의 iPhone / Shot Camera Probe / CameraReports`에서 PC로 옮깁니다.

## 결과를 읽는 법

- 요청 fps와 실제 fps를 구분합니다. 카메라 PTS로 계산한 fps와 실제 도착 시간으로 계산한 fps 중 낮은 값을 최종 값으로 사용합니다.
- 5초 검사에서 유효 PTS 구간이 4초 이상이고 요청의 90% 이상이면 `INPUT_RATE_PASSED`입니다. 이 판정은 입력 처리율만 의미합니다.
- 보고된 누락은 AVFoundation의 `didDrop` 콜백 수입니다. 모든 종류의 센서 내부 손실을 세는 값은 아닙니다. 프레임 간격도 함께 보관합니다.
- 노출은 `AVCaptureDevice.exposureDuration`을 콜백에서 읽은 장치 상태입니다. 특정 프레임에 정확히 대응하는 노출 메타데이터라고 표시하지 않습니다.
- 공 인식은 긴 변 최대 640픽셀의 Y 영상에서 밝은 원형 성분, 주변 대비, YUV 색을 검사합니다. 딥러닝 모델은 없습니다. 검사 시 마지막 Y 샘플을 `.pgm`으로 저장해 방향과 후보를 다시 확인할 수 있습니다.
- 모든 프레임을 쌓아두지 않으며 검사 통계와 마지막 저해상도 샘플만 보관합니다. 실제 타격 전후 원본 영상 저장은 이번 단계에 포함하지 않습니다.
- 앱이 백그라운드로 가거나 카메라가 중단되면 검사는 `INTERRUPTED`로 저장됩니다.

## Windows + 온라인 Mac 빌드

샷 영상 버전 설치 파일은 [v0.2.0 릴리스](https://github.com/mmma3108-rgb/shot-camera-probe-ios/releases/tag/v0.2.0)에서 받을 수 있습니다. 첨부된 `ShotCameraProbe-unsigned.ipa`를 사용합니다.

GitHub Actions의 표준 `macos-15` 환경에서 먼저 순수 Swift 검출·시각 테스트를 실행하고, 실제 iPhone용 arm64 앱을 빌드합니다. 워크플로는 Apple 로그인·인증서 없이 빌드하며 결과물은 **서명되지 않은 IPA**입니다. IPA를 아이폰에 복사하는 것만으로 설치되지는 않습니다.

GitHub → 이 저장소 → Actions → `iPhone camera probe` → 성공한 실행 → `ShotCameraProbe-unsigned-IPA` 아티팩트를 받습니다. ZIP을 풀면 `ShotCameraProbe-unsigned.ipa`가 있습니다.

공개 저장소의 표준 GitHub-hosted runner는 무료입니다. 비공개 저장소는 계정의 무료 할당량·예산을 먼저 확인해야 합니다. 이 워크플로는 한 번에 한 빌드만 실행하고 12분 후 중단하며 아티팩트는 7일 보관합니다. 유료 실행기를 요청하지 않습니다.

## Windows에서 설치

1. [AltStore Classic Windows 공식 안내](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)에 따라 AltServer, Apple 기기 드라이버·iTunes/iCloud 요구사항을 준비합니다. 기존 설치 구성이 있으면 먼저 호환성을 확인합니다.
2. 아이폰을 USB로 연결하고 아이폰에서 이 컴퓨터를 신뢰합니다. Apple 계정 로그인과 인증은 사용자가 직접 진행합니다.
3. AltServer로 AltStore Classic을 설치합니다. 필요한 개발자 신뢰·개발자 모드 단계는 아이폰에서 진행합니다.
4. PC AltServer 아이콘을 Shift를 누른 채 클릭하고 `Sideload .ipa…` → 아이폰 → IPA 파일을 선택하면 USB로 직접 설치할 수 있습니다. 같은 Apple 계정으로 기존 앱 위에 설치합니다. 이 경로로 설치한 앱은 7일마다 같은 IPA를 다시 설치해 서명을 갱신합니다. 아이폰 AltStore Classic의 `My Apps`에서 `+`로 설치하는 경로도 사용할 수 있습니다.
5. 무료 계정 앱은 7일마다 갱신해야 합니다. 만료 전 AltServer로 갱신합니다. 앱을 삭제하면 앱 전용 보고서도 삭제될 수 있으므로 필요한 결과는 공유해 보관합니다.

AltStore **Classic**을 사용합니다. AltStore PAL/App Store/TestFlight 배포물은 아닙니다. 설치 성공 여부는 실제 iOS 버전과 Apple 계정 상태에서 검증해야 합니다.

## 검증 상태

2026-12-22, 커밋 `e7c2b00`의 [샷 영상 버전 Mac 빌드](https://github.com/mmma3108-rgb/shot-camera-probe-ios/actions/runs/51011864248)에서 정지·출발·가림·노출 변화·추적 끊김 검사, 인코딩한 240fps 가상 영상의 방향·시간·JSON 검사, iPhone용 arm64 Release 빌드가 통과했습니다. 새 버전의 실제 iPhone 17 Pro 촬영 처리율과 실제 공 검출 정확도는 아직 측정하지 않았습니다.

2026-12-04, 커밋 `459a91b`의 [GitHub Mac 빌드](https://github.com/mmma3108-rgb/shot-camera-probe-ios/actions/runs/47300747259)에서 시간 계산·정지 후보 테스트와 iPhone용 arm64 Release 빌드가 통과했습니다. 이후 사용자가 아이폰 설치와 실제 수신 240fps를 확인했습니다. 실제 공 판별 정확도는 별도 검증이 필요합니다.

## 근거

- [Apple: capture formats](https://developer.apple.com/documentation/avfoundation/capture-device-formats)
- [Apple: AVCaptureVideoDataOutput](https://developer.apple.com/documentation/avfoundation/avcapturevideodataoutput)
- [Apple: frame drops](https://developer.apple.com/library/archive/technotes/tn2445/_index.html)
- [GitHub: runner billing](https://docs.github.com/en/actions/concepts/billing-and-usage)
- [AltStore: getting started / 7-day expiry](https://faq.altstore.io/altstore-classic/your-altstore)
