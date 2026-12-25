# 말씀암송 (Romans8-App)

오프라인 성경 암송 훈련을 위한 Flutter 네이티브 앱 (Android · iOS · Windows)입니다.

## 주요 기능

- **14권 오프라인 내장 본문**: 로마서 8장, 고린도전서 13장, 시편 1편, 에베소서 1장, 마태복음 21장, 전도서 선별, 제자훈련 1~3권, 사역훈련 2~3권, 303비전 유니게과정 1~2단계
- **분류 필터 & 북마크 모음 암송**: `전체 / 성경암송 / 훈련교재 / 유니게` 필터와 북마크한 구절만 모아 빈칸 암송·시간 완주 연습
- **빈칸 · 음성 암송**
  - Lv.1~5 (20%~100%) 난이도 즉시 변경
  - 단어 개별 탭하여 가리기/보기, **초성 힌트** 토글, 구절 바로 이동 목록
  - 데스크톱 화살표 키(`←` / `→`) 이동 지원
  - 음성 채점 결과 단어별 일치/보완 표시 및 구절별 최고 정확도 자동 저장
- **시간 제한 완주 암송 (노래방 · 일괄 채점)**
  - 분량 기반 **추천 시간** 자동 계산 + `5/6/7/8분` 프리셋 + `-30초 / +30초` 미세 조절
  - `가사 전체 보기` / `빈칸 난이도 적용`, `한 절씩 보기` / `전체 누적 보기`
  - **일시정지 / 계속**, 오프스크린 자동 스크롤, 저전력 렌더링 최적화
  - 결과 화면에서 단어별 정오표, 인식된 전체 음성 확인, 북마크 저장, **보완 필요 구절 집중 암송**
- **온디바이스 음성 인식**
  - Android / iOS: `speech_to_text` (연속 받아쓰기 자동 재시작 및 한국어 로케일 자동 선택)
  - Windows: 로컬 `whisper.cpp` (`ggml-base.bin` 1회 자동 다운로드, 무음 감지, 취소/타임아웃 지원, 정답 텍스트 프롬프트 누출 방지)
- **소리내어 성경 읽기 (오프라인 TTS)**
  - 네이티브 OS TTS (`flutter_tts`: Android TextToSpeech · iOS AVSpeechSynthesizer · Windows WinRT/SAPI) 사용
  - 구절별 듣기, 연속 낭독, 속도(`0.8× ~ 1.4×`), 반복(`1회 / 3회 / 무한`), 번호 읽기, 한국어 음성 선택 지원
  - Windows에서 한국어 음성이 보이지 않으면 `설정 > 시간 및 언어 > 언어 및 지역 > 한국어 > 음성 옵션`에서 추가 가능

## 개발 및 검증

```bash
flutter pub get
flutter analyze
flutter test
```

## 빌드

- Android: `flutter build apk --release`
- Windows: `flutter build windows --release` (배포 시 `whisper/whisper-cli.exe` 동봉 — `.github/workflows/build.yml` 참고)
- iOS: `flutter build ios --release --no-codesign`

