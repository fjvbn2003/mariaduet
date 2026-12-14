# mariaduet 운영 가이드

[두 VM 순차 재부팅 결과](../test/results/operations.md#rolling-reboot) · [관찰 기록](../test/results/rolling-reboot.json)

[English](operations.md) · [빠른 시작](../README.ko.md#빠른-시작) · [보안](../SECURITY.md)

## 복제가 정상인지 확인하기

노드를 시작한 계정으로 실행합니다. 예시는 기본 컨테이너와 설정을 사용합니다. 설치할 때 변경했다면 `--name` 옵션을 동일하게 지정합니다.

```sh
bin/mariaduet check --json --timeout 5
bin/mariaduet check --prometheus --max-lag-seconds 10
```

`check`는 기존 상태만 읽습니다. 실제 테스트 쓰기가 허용될 때 `status`를 사용합니다. 데이터 자체는 `verify`로 별도 비교합니다. 부하가 클 수 있으므로 쓰기가 적은 시간에 실행합니다.

| 신호 | 해석 |
| --- | --- |
| 종료 코드 0 | 지정한 기준을 통과했습니다. |
| 종료 코드 1 | 오류 원인을 확인합니다. 형식이 유효한 장애 보고서도 수집해야 합니다. |
| 그 외 코드 또는 보고서 누락·형식 오류 | 수집 실패로 처리하고 설정, 권한, 런타임을 확인합니다. |
| JSON 스키마 1 | `tool`, `healthy`, `nodes`(`local`, `peer`), `reasons`, 숫자형 `metrics`가 있습니다. 빠진 측정값은 알 수 없는 상태입니다. |
| Prometheus | `duet_healthy{tool="mariaduet"}`은 1 또는 0입니다. `duet_node_up`은 응답 여부를, `duet_fault`는 현재 발생한 오류만 표시합니다. 도구별 측정값은 `duet_mariaduet_`로 시작합니다. |

위 임계치는 예시입니다. `--timeout`은 개별 조회마다 1~999초로 지정하며 기본은 5초입니다. 전체 명령에는 별도 시간 제한을 둡니다. 조회 권한이 부족해도 응답 실패로 표시될 수 있습니다.

두 서버 ID가 각각 1과 2인지 확인하고, 바이너리 로그와 GTID 설정, 각 방향의 원본 ID, I/O 및 SQL 스레드 상태와 지연을 읽습니다.

- `lag_seconds`는 두 방향의 `Seconds_Behind_Master` 중 큰 값입니다. 지연을 알 수 없거나 스레드가 멈추면 실패합니다. 기본 지연 상한은 없습니다.
- 지연이 0이어도 같은 키의 값이 다를 수 있습니다. 쓰기가 멈춘 시점에 `verify`로 데이터 차이를 정기적으로 확인합니다.

## 주기적으로 수집하기

이 저장소 옆에 [Duet Lab](https://github.com/fjvbn2003/duet-lab/blob/main/README.ko.md)을 받아 두고 같은 운영 계정에서 매분 아래 명령을 실행합니다. node_exporter에 미리 설정한 전용 디렉터리에 수집 계정의 쓰기 권한과 내보내기 프로세스의 읽기 권한이 필요합니다.

```sh
../duet-lab/duet-lab collect --pair west --directory /var/lib/node_exporter/textfile_collector \
  bin/mariaduet --max-lag-seconds 10
```

[수집기 설정과 경보 규칙](https://github.com/fjvbn2003/duet-lab/tree/main/monitoring)은 점검 실패와 파일 누락, 갱신 지연을 다룹니다. 경보를 받으면 원인을 조사합니다. 이 신호만으로 역할 변경이나 복구를 자동 실행하지 마세요.

## 복구 순서

컨테이너를 시작·중지하는 작업은 같은 OS 계정과 컨테이너 이름에 한해 로컬 잠금으로 보호합니다. 다른 장비나 계정에서는 동시에 작업할 수 있습니다. 작업 전 양쪽 담당자와 일정을 조율하고, 별도 백업과 두 노드의 역할, 마지막으로 확인한 애플리케이션 쓰기를 기록합니다.

1. 양쪽에서 `SHOW SLAVE STATUS\G`로 원본 서버 ID와 GTID 도메인을 확인하고 나서 스레드를 재시작합니다. 한 트랜잭션에는 다른 행도 있을 수 있습니다. `resume --skip`을 검토하기 전에 바이너리 로그와 실패한 트랜잭션을 보존합니다.
2. 쓰기를 중단하고 양쪽을 따로 백업합니다. 충돌한 데이터베이스를 비교합니다. 같은 행을 동시에 바꾸면 각 서버에 **상대 사업장의 값**이 남을 수 있습니다. 두 값을 직접 보고 현재 어느 서버의 행을 남길지 정합니다.
3. 같은 기준으로 **두 서버 모두**에서 미리 봅니다. 예시는 서버 ID 1에 있는 현재 값을 선택합니다. 어느 쪽이든 작업이 남으면 종료 코드가 1일 수 있습니다. `--max-rows`는 로컬 복사 계획 전체에 적용합니다. 한도만큼만 부분 복사하지 않습니다.
4. 호환되지 않는 열이나 누락된 테이블, 기본 키가 없는 행 차이, 추가 고유 키, 트리거, 외래 키는 직접 처리합니다. 검토 후 양쪽에서 `--dry-run`을 빼고 실행한 뒤 다시 검사합니다. 각 복구는 바이너리 로그를 끄고 로컬에 씁니다. 지운 행이 되살아날 수 있고, 중도 실패하면 이미 복사한 묶음은 남을 수 있습니다.

```sh
bin/mariaduet verify --database app --wait 60
bin/mariaduet repair --database app --keep 1 --dry-run --max-rows 50
```

비교 범위는 기본 테이블입니다. 일부 스키마 속성과 행 해시 집계를 비교하고 차이가 있는 테이블의 기본 키를 대조합니다. 자세한 한계는 [비교·복구 설계](design.md#verify)에 정리했습니다.

## 먼저 연습하기

[Duet Lab](https://github.com/fjvbn2003/duet-lab/blob/main/README.ko.md)에서 `./duet-lab run mariadb --report report.html`로 통신 단절, 데이터 차이와 복구를 재현합니다. 임시 Docker 컨테이너를 직접 생성하므로 운영 서버 주소가 필요 없습니다.

## 서비스 종료와 재시작

`down`은 컨테이너 이름과 구성 정보를 확인하고, 중지된 컨테이너만 ID로
제거합니다. 이미 없는 컨테이너는 정상으로 처리합니다. 런타임에 연결할 수 없거나
중지를 확인하지 못하면 실패합니다. 이때 상대 노드를 승격하지 마십시오.
기존 쓰기 경로를 차단하고 실제 프로세스와 서비스 관리자 상태를 확인하십시오.

systemd로 관리하는 서비스는 `systemctl --user`로 제어합니다.
직접 실행하는 CLI와 자동 재시작 정책이 동시에 컨테이너를 관리하지 않도록 하십시오.
유닛 파일을 갱신한 뒤에는 `systemctl --user daemon-reload`를 실행합니다.

<a id="replication-registration"></a>

## 복제 계정 등록 오류

`status`에 `IO No`와 함께 `COM_REGISTER_SLAVE failed` 및 오류 1045가
표시되면 애플리케이션 쓰기를 멈추고 양쪽을 확인하세요. 일반 SQL 접속이
가능한 상태에서도 복제 스레드는 정지해 있을 수 있습니다.

1. 노드 ID, 상대 주소, TLS 요구 조건, 원래 설정한 공유 비밀을 기존 비밀 관리
   절차에 따라 확인하세요. 비밀이나 전체 오류 SQL을 이슈에 올리지 마세요.
2. 양쪽을 백업하세요. 초기화 중 등록이 실패한 경우 두 CLI를 업데이트한 뒤
   등록을 거부한 서버에서 기존 컨테이너 이름과 TLS 설정으로
   `bin/mariaduet join`을 실행하세요. 이어서 I/O 스레드가 멈춘 노드에서도
   같은 작업을 합니다. 원래의 데이터 디렉터리를 유지하세요.
3. **두 노드 모두** `bin/mariaduet check --json`을 실행하세요. 정상이면
   `bin/mariaduet status`로 테스트 쓰기를 확인하고 `bin/mariaduet verify --wait 60`으로
   데이터를 비교하세요. 고객에게 성공으로 응답한 쓰기도 대조한 뒤 트래픽을
   재개하세요. 오류가 계속되면 계정과 접근 정책, 바이너리 로그 이력을 조사하세요.
   인증 오류를 해결하려고 트랜잭션을 건너뛰면 안 됩니다.

### 재현 조건

MariaDB 11.8.10의 새 두 노드에 `--on-conflict stop`을 설정하고 두 번째
노드의 권한 부여 직전에 10초 지연을 넣었습니다. 기존 버전에서는 권한이 없는
계정으로 첫 번째 노드가 접속해 등록이 실패했습니다. 수정판은
[GRANT 문](https://mariadb.com/docs/server/reference/sql-statements/account-management-sql-statements/grant)
한 번으로 계정, TLS 요구 조건과 권한을 설정합니다. Rocky Linux 9.8의 임시
VM에서 동일하게 지연시켰을 때 두 노드 모두 I/O 및 SQL 스레드가 동작하고
데이터 비교도 통과했습니다. `make unit`에서 권한보다 먼저 복제 계정이
노출되지 않도록 확인합니다.
