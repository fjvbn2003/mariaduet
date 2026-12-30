# mariaduet 운영 가이드

[두 VM 순차 재부팅 결과](../test/results/operations.md#rolling-reboot) · [관찰 기록](../test/results/rolling-reboot.json)

[English](operations.md) · [빠른 시작](../README.ko.md#빠른-시작) · [보안](../SECURITY.md)

<a id="one-application-writer"></a>
## 쓰기 서버 한 대만 열기

두 노드에 모두 `--read-only`를 사용합니다. 전용 앱 계정에는 `READ ONLY ADMIN`과
관리 권한을 주지 마세요. [MariaDB의 읽기 전용 정책](https://mariadb.com/docs/server/ha-and-performance/standard-replication/read-only-replicas)에서도
복제와 권한을 가진 관리자의 쓰기는 가능합니다. 역할 상속, 권한을 가진 저장 프로시저,
트리거와 앱 접속 경로를 따로 점검하세요. 명령은 서버 변수와 복제 상태를 읽습니다.
개별 권한이나 진행 중인 트랜잭션까지 통제할 수 없습니다.

### 새 서버 두 대 구성하기

처음 쓰는 볼륨에서는 MariaDB 이미지가 시스템 테이블을 준비하려고 임시 서버를
띄웁니다. 로그에 처음 `ready for connections`가 찍혀도 아직 TCP로 접속할 수 없는
단계일 수 있습니다. `up`이 끝날 때까지 기다리세요. 이때 `join`이
`SELECT @@global.skip_networking`의 결과가 `0`인지 확인합니다. 시간이 초과되면
볼륨을 보존하고 로컬 로그와 저장 장치 상태부터 살펴보세요. 양쪽의 준비가 끝난 뒤
앱을 연결하기 전에 `check --writer none --json`으로 쓰기가 닫혀 있는지 확인하세요.

아래 주소는 사설망의 실제 주소로 바꾸세요. 신뢰하는 네트워크를 사용하고 3306 포트는
상대 서버와 승인한 클라이언트에만 여세요. 앱 연결은 아직 차단해 둡니다.
접근을 제한한 디렉터리에서 비밀 파일을 한 번 만든 뒤 두 서버에 안전하게 배포합니다.

```sh
(umask 077; set -C; bin/mariaduet secret > duet.secret)
```

A에서 처음 구성하는 빈 1번 서버만 `--first`로 시작합니다.

```sh
bin/mariaduet up --node-id 1 --first --peer 192.0.2.12 --publish 192.0.2.11:3306:3306 \
  --secret-file duet.secret --data orders-data --read-only
```

B에서는 2번 서버를 시작합니다.

```sh
bin/mariaduet up --node-id 2 --peer 192.0.2.11 --publish 192.0.2.12:3306:3306 \
  --secret-file duet.secret --data orders-data --read-only
```

양쪽에서 아래 명령을 실행합니다. 실패하면 쓰기를 열지 마세요.

```sh
bin/mariaduet check --writer none --json
bin/mariaduet verify --wait 60
```

### 운영자 승인과 전환

1. 앱 경로를 차단하고 연결 풀과 진행 중인 트랜잭션을 비웁니다. 두 서버의 제어권과
   백업을 확인합니다. 실제 앱 계정으로 양쪽 모두 테이블 변경이 거절되는지 확인합니다.
2. 승인 후 A의 관리용 SQL 세션에서 서버 ID를 확인하고 `SET GLOBAL read_only=OFF`를
   실행합니다. 양쪽에서 `bin/mariaduet check --writer 1 --json`을 실행하고 실제 계정의
   권한을 점검한 뒤 A로만 쓰기를 보냅니다. 같은 옵션에 `--prometheus`를 붙여 감시합니다.
3. 계획된 전환 때는 쓰기를 막고 진행 중인 요청을 마무리합니다. A에서
   `SET GLOBAL read_only=ON`을 실행합니다. `--writer none`, 양쪽의 실제 계정,
   데이터 비교와 승인된 쓰기 목록의 대조를 마친 뒤 운영자가 승인하면
   B에서만 `SET GLOBAL read_only=OFF`를 실행합니다. 양쪽에서 `--writer 2`를
   확인한 뒤 B로만 쓰기를 보냅니다.
4. 한쪽에 연결할 수 없으면 앱 쓰기를 차단하고 생존 서버의 모드를 유지합니다.
   타임아웃으로 상대 서버 정지를 판단하지 마세요. 연결을 복구하거나 독립적인
   수단으로 상대를 격리하고 손실 여부를 대조한 뒤 복구를 판단합니다.
   모니터나 스케줄러에 쓰기를 여는 SQL을 등록하지 마세요.

전환할 때는 먼저 앱 연결을 막고 양쪽에서 `serve --writer none`을 실행하세요.
위 절차를 마친 뒤 [두 서버에 같은 번호를 지정합니다](routing.ko.md#운영자가-정한-서버에만-연결하기).
1번을 지정했다면 A만 200을 답해야 합니다. 상대 조회가 실패하면 양쪽 다 503을 답합니다.
통신이 돌아오면 원래 지정한 곳이 다시 200을 답할 수 있으니 운영자가 복구를 승인할 때까지
앱 연결은 따로 막아 두세요.

`--writer` 값은 어느 쪽에서 조회해도 서버 ID 기준입니다. 양쪽의 엄격한 복제 정책도
함께 확인합니다. `local_` 또는 `peer_` 뒤에 `writer_unknown`, `unexpected_writer`,
`writer_missing`, `conflict_policy`가 붙으면 원인을 확인하세요. 종료 코드 1이면
전환하지 않습니다. `--writer`를 생략하면 쓰기 권한 배치가 점검 대상에서 빠집니다.

### 앱이 XA를 쓴다면

3단계에서 두 서버를 모두 닫은 뒤 권한을 넘기기 전에 양쪽에서 검사하세요.

```sh
bin/mariaduet check --writer none --check-xa --json
```

거래가 남았거나 한쪽을 확인하지 못하면 쓰기를 계속 막습니다. 거래 관리자가
처리를 마친 뒤 두 서버의 행과 앱 응답을 대조하세요. [2번 주문 시험](xa.ko.md)에서
취소와 확정 모두 마지막 대기 건수는 0이었지만 남은 주문은 달랐습니다.
이 옵션은 `check`에서만 동작합니다. `serve`는 결정을 기다리는 거래를 세지 않습니다.

### 재시작과 업그레이드

`--read-only`는 시작 시 `--read-only=ON`과 `--on-conflict stop`을 설정합니다.
`--server-arg`와 `continue` 정책은 함께 쓸 수 없습니다. SQL로 일시 허용한 쓰기는
재시작하면 닫힙니다. 살아 있는 프로세스는 직접 닫을 때까지 쓸 수 있습니다.
설정 디렉터리의 `read-only` 파일은 이름과 서버 ID를 기록합니다. 같은 설정,
데이터와 부팅 정책을 유지하세요. 다른 디렉터리, 예전 유닛이나 런타임 직접 실행은
이 확인을 우회할 수 있습니다. 자격 증명과 설정도 데이터와 함께 백업합니다.

기존 서버는 먼저 앱을 격리하고 양쪽 쓰기를 막고 백업합니다. 관리 유닛을 멈추거나
직접 띄운 컨테이너에 `down`을 실행합니다. 양쪽 모두 기존 옵션에 `--read-only`를
더하고 `--first`는 빼고 다시 구성합니다. Quadlet은 `up` 대신 `quadlet`을 실행하고
사용자 유닛을 다시 읽고 시작한 다음 `join`을 실행합니다. 양쪽의 `--writer none`을
확인한 뒤에만 한쪽을 엽니다. [두 VM의 관찰 기록](../test/results/application-writer.md#한국어)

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

## 필수 테이블 검증

두 노드의 애플리케이션 쓰기와 DDL을 멈춥니다. 필수 이름은 신뢰할 수 있는 배포 명세에서
가져옵니다. 다음 예에서는 주문 테이블과 감사 이력이 모두 있어야 합니다.

```sh
bin/mariaduet check --json
bin/mariaduet verify --database shop --require-table shop.orders \
  --require-table shop.audit --wait 60 --json
```

`--database`로 비교할 DB를 고르고 필수 이름마다 `--require-table`을 반복합니다.
정확한 이름을 사용하고 DB와 테이블 사이에 점 하나를 넣습니다. 선택한 DB의 나머지
검사 대상도 모두 비교합니다. `--database`를 생략하면 모든 대상 DB를 확인합니다.

| 종료 코드 | 의미 |
| --- | --- |
| 0 | 필수 테이블을 포함한 검사 결과가 같습니다. 실제 테이블의 행 수는 0일 수 있습니다. |
| 1 | 한쪽에만 있는 테이블 등 차이가 있을 수 있습니다. 진단 메시지와 상태를 확인하세요. |
| 2 | 비교할 수 없습니다. 지정 DB에 user base table이 있는지, 비교 목록이 비었는지, 양쪽 모두에서 빠진 필수 테이블이나 조회 오류가 있는지 확인하세요. |

전체 DDL, 뷰, 시퀀스, 트리거, 루틴, 권한과 시스템 버전 관리 테이블의 이력은
별도로 대조하세요. 서버 ID만으로 호스트를
확인할 수 없으므로 접속 대상을 확인하고 `check --writer`로 쓰기 정책도 점검합니다.
`--require-table`은 `verify`에 적용됩니다. `repair`의 대상은 따로 검토하고
`--dry-run`으로 먼저 확인하세요.

두 서버는 따로 읽습니다. 중간에 변경한 후 되돌린 내용은 놓칠 수 있고 집계 해시가
충돌할 수도 있습니다. 트래픽을 다시 열기 전에 승인한 쓰기 내역과 업무 규칙을
별도로 대조하세요. 비교 결과로 쓰기 서버를 자동 전환하지 않습니다.
[재현 시험](../test/results/verify-scope.md#한국어)

<a id="after-an-update"></a>
## 업데이트한 뒤 확인하기

이전 버전은 FLOAT 열을 여섯 자리까지만 비교하고 복사했으며, 시스템 버전 관리
테이블(`WITH SYSTEM VERSIONING`)은 비교하지 않았습니다. 상대 노드에서 다시 채웠거나
`repair`를 실행한 노드에는 반올림된 FLOAT 값이 남아 있을 수 있고, 예전 `verify`는
이를 같다고 표시했습니다.

1. 양쪽 호스트의 CLI를 업데이트합니다. 컨테이너와 유닛은 그대로 둡니다.
2. 쓰기를 멈추고 `bin/mariaduet verify --wait 60`을 실행합니다.
3. FLOAT 열이 있는 테이블이 다르다고 나오면 어느 노드에 원래 값이 있는지 확인합니다.
   다시 채운 적이 **없는** 노드입니다. 표시된 행 몇 개를 양쪽에서
   `SELECT CAST(col AS DOUBLE)`로 확인하세요. 다른 노드를 바로잡기 전에는 원래 값이
   있는 노드를 비우거나 다시 채우지 마세요.
4. 그 노드의 ID를 N으로 하여 양쪽에서 `repair --keep N`을 실행합니다.
   먼저 `--dry-run`으로 확인하세요.

`repair`가 거부하는 테이블은 `SET SESSION sql_log_bin=0`을 실행한 세션에서 직접
고칩니다. 시스템 버전 관리 테이블을 고치면 그 노드의 이력에 행이 추가됩니다.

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
4. 호환되지 않는 열이나 누락된 테이블, 기본 키가 없는 행 차이, 추가 고유 키, 트리거, 외래 키, 시스템 버전 관리 테이블, FLOAT 기본 키는 직접 처리합니다. 검토 후 양쪽에서 `--dry-run`을 빼고 실행한 뒤 다시 검사합니다. 각 복구는 바이너리 로그를 끄고 로컬에 씁니다. 지운 행이 되살아날 수 있고, 중도 실패하면 이미 복사한 묶음은 남을 수 있습니다.

```sh
bin/mariaduet verify --database app --wait 60
bin/mariaduet repair --database app --keep 1 --dry-run --max-rows 50
```

`repair`는 복사한 행을 다시 읽습니다. `still do not match the peer after the copy`와 함께 종료 코드 1이 나오면 행이 복사되지 않았거나 그사이 상대 노드에서 바뀐 것입니다. 다시 시도하기 전에 `verify`를 실행하세요.

비교 범위는 기본 테이블과, 시스템 버전 관리 테이블의 현재 행입니다. 일부 스키마 속성과 행 해시 집계를 비교하고 차이가 있는 테이블의 기본 키를 대조합니다. 자세한 한계는 [비교·복구 설계](design.md#verify)에 정리했습니다.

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

<a id="if-filling-an-empty-node-breaks-off"></a>
## 빈 노드를 채우다가 중단된 경우

`This node is only partly filled`는 상대 노드에서 복사가 끝나지 않았다는 뜻입니다.
노드를 비우기 전까지 `join`은 이 노드를 거부합니다. 먼저 원인을 해결하세요. 예를
들어 상대 노드에 없는 테이블을 가리키는 뷰가 있을 수 있습니다. 그런 다음 채우던
노드에서 `down`을 실행하고, 데이터 볼륨을 지우거나(`podman volume rm mariaduet-data`
또는 `--data`에 준 이름) 데이터 디렉터리를 비운 뒤 원래의 `up`을 다시 실행합니다.
상대 노드에서는 절대 실행하지 마세요.

`WARNING: FLOAT values were copied with 6 digits only`는 정확히 복사하지 못한 테이블을
알려 줍니다. 값이 다르면 `verify`에도 나옵니다. 원래 값은 상대 노드에 남아 있으므로
그 값으로 직접 고치세요. 쓰기를 다시 받기 전에 고쳐야 합니다. 기본 키가 없으면 행을 모든
열의 값으로 찾기 때문에, 기본값인 `--on-conflict continue`에서는 반올림된 행을 상대
노드가 나중에 바꿔도 이쪽에는 적용되지 않고 `status`는 계속 `HEALTHY`로 나옵니다.

<a id="changing-the-shared-secret"></a>
## 공유 비밀 바꾸기

두 노드의 비밀은 같아야 합니다. 양쪽을 모두 바꿀 때까지 복제 접속은 거절되고, 각
노드의 쓰기는 자기 바이너리 로그에 쌓입니다. 재시작하지 않는 노드에는 애플리케이션이
계속 접속할 수 있습니다.

1. 새 비밀을 한 번 만들어 두 호스트에 안전하게 배포합니다.

   ```sh
   (umask 077; set -C; bin/mariaduet secret > duet-new.secret)
   ```

2. 첫 번째 노드에서 `down`을 실행한 뒤, 원래의 `up` 명령에서 `--first`를 빼고
   `--secret-file duet-new.secret`을 지정해 실행합니다. 이때 상대 노드로의 접속은
   아직 거절됩니다.
3. 두 번째 노드에서도 똑같이 합니다.
4. 양쪽에서 `bin/mariaduet check --json`과 `bin/mariaduet verify --wait 60`을
   차례로 실행합니다.

Quadlet을 쓴다면 유닛을 멈추고, 새 파일로 원래의 `quadlet` 명령을 실행하고,
`systemctl --user daemon-reload`를 실행한 뒤 유닛을 시작하고 `join`을 실행합니다.

`join`은 실행할 때마다 자기 접속에 현재 비밀을 저장합니다. 이전 버전에서 새 비밀로
시작한 뒤 `status`에 `Access denied`가 나온다면 CLI를 업데이트하고 양쪽에서 `join`을
실행하세요. 상대 노드가 응답하지 않고 아직 적용하지 못한 변경이 있으면 `join`은 접속
설정을 그대로 두고 그 사실을 알립니다. 나중에 다시 실행하세요.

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

### 등록 오류 1045 재현과 복구 결과

MariaDB 11.8.10 시험 환경에서 이전 `5d29036` 설정의 계정 생성과 권한 부여 사이에
10초 지연을 넣어 오류를 재현했습니다. 첫 행은 양쪽에 도착했습니다. 등록 실패 중
B가 두 번째 행을 받았을 때 A에는 한 행만 있었고 검사 결과는 `local_replication_stopped`였습니다.
CLI 교체 후 원본 볼륨을 유지한 채 B, A 순으로 `join`을 실행했습니다. 양쪽 모두
`check`와 `verify`에 통과했고 두 행의 값이 같았습니다. GTID 초기화, 이벤트 건너뛰기,
행 복구 명령은 쓰지 않았습니다. 필요한 바이너리 로그가 남아 있던 경우의 결과입니다.

## 포트 설정

새 설치 시 기본 호스트 주소는 `127.0.0.1`입니다. 해당 포트는 3306입니다.
원격 복제에는 [빠른 시작](../README.ko.md#빠른-시작)처럼 각 서버의 실제 사설망
주소를 지정하세요. `--publish`를 하나 이상 주면 기본 매핑 전체를 대체합니다.
호스트 주소 없이 포트만 넘기면 모든 인터페이스에 열릴 수 있습니다.

기존 컨테이너나 유닛에는 설치 당시 설정이 남습니다. 점검 전에 원래 옵션을
기록하세요. 직접 실행하거나 새 유닛을 만들 때마다 필요한 사설 주소 매핑을
명시하세요. 쓰기를 멈추고 백업과 양쪽 상태를 확인한 뒤 한 대씩 교체합니다.
먼저 복제 상태와 데이터를 확인하고 다음 노드로 넘어가세요.

런타임의 `port` 출력과 방화벽, 다른 컨테이너에서 가능한 경로도 점검하세요.
로컬 사용자나 같은 브리지에 연결된 컨테이너에는 이 제한이 충분하지 않습니다.
[Docker의 포트 게시 설명](https://docs.docker.com/engine/network/port-publishing/)에
따르면 28.0.0 미만에서는 같은 L2 네트워크에서도 로컬 포트에 접근할 수 있습니다.
[Podman 포트 설정](https://docs.podman.io/en/latest/markdown/podman-run.1.html)도
확인하고 필요한 상대와 클라이언트만 허용하세요.
