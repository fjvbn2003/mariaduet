# mariaduet

[English](README.md) · [그림으로 보기](#수신-확인과-sql-스레드의-시차) · [빠른 시작](#빠른-시작) · [모니터링과 복구](docs/operations.ko.md) · [로드 밸런서](docs/routing.ko.md) · [Wiki](https://github.com/fjvbn2003/mariaduet/wiki) · [기여 안내](CONTRIBUTING.ko.md) · [보안 제보](SECURITY.md) · [![CI](https://github.com/fjvbn2003/mariaduet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/fjvbn2003/mariaduet/actions/workflows/ci.yml)

**MariaDB 두 대를 연결하고 값이 달라진 행을 찾습니다.**
mariaduet은 Podman 또는 Docker에서 양방향 GTID 복제를 설정합니다.
연결이 복구되면 다른 행을 확인하고, 어느 쪽을 기준으로 삼을지 정한 뒤
복사할 행 수를 제한해 복구를 미리 볼 수 있습니다. 세 번째 투표 노드는 없습니다.

[B가 `v2` 수신을 확인했는데도 조회하면 `v1`이 나온 이유](https://fjvbn2003.github.io/duet-lab/cases/ko/mariaduet.html). 반동기 복제 실험에서 B의 SQL 스레드를 멈췄습니다. 필요한 GTID가 적용되고 실제 행을 읽을 수 있을 때까지 트래픽 전환을 보류하세요. [설치 없이 재생](https://fjvbn2003.github.io/duet-lab/?engine=mariadb&lang=ko).

## 같은 InnoDB 행을 양쪽에서 읽은 결과

`main`에서 **Code → Download ZIP**을 선택하고 압축을 푼 `mariaduet-main` 폴더에서 실행하세요. Git으로 받았다면 저장소 최상위 폴더를 사용하세요.

[별도 시험](test/results/two-guest.json)에서 두 VM 사이의 연결을 끊고 A에 `v2`를 썼습니다. Python 3.9 이상으로 양쪽에서 InnoDB 행 하나를 읽은 기록을 재생합니다. 서버 접속이나 설정 변경은 없습니다.

```sh
python3 -I -B test/replay.py --lang ko
```

예상 출력

```text
mariaduet  기록 재생
연결  A=v1  B=v1  검사 통과
단절  A=v2  B=v1  peer_unavailable
재연결  A=v2  B=v2  검사 통과
```

연결이 끊긴 동안 B는 `v1`을 돌려줬습니다. 마지막 줄은 한 행을 다시 읽은 결과입니다. B로 조회를 보내기 전에는 앱이 기다리는 GTID가 반영됐는지 확인하고 해당 행도 읽어야 합니다.

### 수신 확인과 SQL 스레드의 시차

[![두 번째 변경을 수신한 B에서 아직 v1만 읽힙니다. A의 마지막 쓰기는 v2입니다.](docs/recovery.ko.svg)](https://fjvbn2003.github.io/duet-lab/flow.html?tool=mariaduet&lang=ko&step=1)

이번에는 반동기 복제를 켜고 B의 SQL 스레드만 멈췄습니다. B가 두 번째 변경을 받았는데도 테이블에는 첫 행만 남아 있었습니다. 같은 GTID로 대기한 결과가 `-1`에서 `0`으로 바뀐 뒤 두 번째 행을 확인했습니다.

[직접 조작하기](https://fjvbn2003.github.io/duet-lab/flow.html?tool=mariaduet&lang=ko&step=1) · [짧은 GIF 보기](https://fjvbn2003.github.io/duet-lab/animations/mariaduet.ko.gif) · [복구 전 확인 순서](https://github.com/fjvbn2003/duet-lab/wiki/Recovery-decisions-KO)

## 배포 전 확인 사항

**한 곳에서만 쓰기를 받으려면** 양쪽에 `--read-only`를 넣고 시작하세요.
일치 여부를 확인한 운영자가 한 곳만 엽니다. 재시작한 서버는 일반 앱의 쓰기를
다시 거절합니다. `check --writer 1`로 A만 열렸는지 확인하세요.
로드 밸런서를 쓰면 [두 서버의 점검 프로그램에 같은 번호를 지정하세요](docs/routing.ko.md#운영자가-정한-서버에만-연결하기).
상대 조회가 실패하면 기존 쓰기 서버도 `/writer`에 503을 답합니다.
`up`의 기본 설정은 양쪽 쓰기입니다.

[설정과 전환 절차](docs/operations.ko.md#one-application-writer) · [두 VM 시험](test/results/application-writer.md#한국어)

**168번까지 답을 받고 연결이 끊겼습니다.**
[169번을 다시 보내도 될까요?](docs/reply.ko.md) 세 번 중 한 번은 이미 양쪽에 있었습니다.

**앱 연결이 끝난 뒤에도 주문이 남을 수 있습니다.** [2번 주문이 양쪽에서 한 건씩 보인 이유](docs/xa.ko.md)와
`check --writer none --check-xa`로 전환을 멈춘 시점을 확인하세요.

MariaDB가 양방향으로 변경을 보냅니다. mariaduet은 두 노드의 초기 데이터를 맞추고
복제가 따라잡은 뒤에도 남아 있는 차이를 찾습니다. 실행 파일 하나와 Python 표준
라이브러리로 다음 작업을 할 수 있습니다.

- `up`으로 컨테이너를 띄우거나 `quadlet`으로 Podman 유닛을 만듭니다.
- `join`은 빈 노드에 상대의 데이터와 계정을 복사하고 복제를 이어 갈 위치를 설정합니다.
- `status`는 이쪽에서 쓴 값이 상대에게 도착하는지 확인합니다.
  `serve`는 로드 밸런서가 쓰기를 허용한 서버를 찾도록 HTTP로 상태를 알립니다.
- `verify`로 두 노드의 행을 비교합니다. `repair`는 운영자가 선택한 기준에 따라
  상대의 행을 가져옵니다. 충돌로 멈춘 복제는 `resume`으로 다시 시작할 수 있습니다.
- `version`은 도구, 런타임, 서버 버전과 이미지의 다이제스트를 출력합니다.

[서버 두 대에서 쓰는 순서(영어)](examples/README.md) · [설계 노트(영어)](docs/design.md) · [실측한 시나리오(영어)](docs/scenarios.md) · [변경 기록(영어)](CHANGELOG.md)

> **복제가 정상으로 돌아와도 같은 키에 다른 값이 남을 수 있습니다.**
> 기본 비동기 구성에서는 통신이 끊겨도 양쪽에서 쓰기를 받을 수 있습니다.
> 두 서버가 각자 같은 행을 수정하면 재연결 뒤 A에는 B의 값이, B에는 A의 값이
> 남기도 합니다. 두 곳에서 각각 잔액을 1씩 줄여도 결과에 한 번만 반영될 수 있습니다.
> 성공 응답 직후 서버가 멈추면 다른 서버에 그 쓰기 자체가 없을 수도 있습니다.
>
> 쓰기를 멈추고 두 사본을 따로 보존하세요. `mariaduet verify`가 표시한 키를 두 서버에서 조회한 뒤
> `--keep`에 넣을 노드 번호를 정합니다. [복구 계획](#repair)을 `--dry-run`으로 먼저
> 검토하세요. `--max-rows`를 넘으면 계획 전체가 거부됩니다. 적용하면 기존 값을
> 덮어쓸 수 있고 충돌 기록이 남지 않습니다. 어느 쪽이 맞는지 모르면 여기서 멈추세요.

mariaduet [0.1.0](CHANGELOG.md)은 실험 단계입니다. MariaDB 11.8.10으로 두
환경에서 실측했고, 두 환경 모두 노드 두 개를 한 기계 안의 컨테이너로 띄웠습니다.
한 환경은 Rocky Linux 9.8(x86_64)의 rootless Podman 5.8.2이고, 다른 환경은
macOS(arm64, Docker Desktop)의 Docker 29.7.2입니다. 이 저장소의 CI는 같은
시나리오를 GitHub의 Ubuntu 24.04 러너에서 rootless Podman 4.9.3과 Docker
28.0.4로 다시 돌립니다. 정확한 버전과 이미지 digest,
로그 파일은 아래 [실측 환경](#실측-환경)에 있습니다. [VM 두 대를 쓴 후속 시험](docs/two-host-test.md)에서는
복제 단절, 충돌 복구 한도, 컨테이너 강제 종료와 5만 행 재구축을 확인했습니다. 라이선스는
[MIT No Attribution](LICENSE)입니다.

<a id="왜-galera-나-주-서버와-대기-서버-구성을-쓰지-않는가"></a>

## Galera와 주·대기 구성의 차이

- **Galera** 구성에서 두 표를 동등하게 주고 통신을 끊으면 과반수가 사라집니다.
  [서로 다른 키 두 개를 삽입한 실험](test/results/replication-modes.md#두-표와-서로-다른-키)에서
  Galera는 두 건 모두 WSREP 오류 1047로 거부했고 기본 mariaduet은 두 건
  모두 받았습니다. 통신을 복구하자 Galera는 강제 부트스트랩 없이 다시 연결됐습니다.
  정상 종료는 이 실험에서 다루지 않았습니다. `garbd`로 세 번째 표를 더하면
  [과반수 조건](https://mariadb.com/docs/galera-cluster/high-availability/understanding-quorum-monitoring-and-recovery)이 달라집니다.
- **주 서버와 대기 서버** 구성은 이번에 시험하지 않았습니다. 이 구성에는 대기 서버가 언제 넘겨받을지 정하는 장치와,
  옛 주 서버가 두 번째 주 서버로 되살아나지 못하게 막는 장치가 필요합니다. 기계가
  두 대뿐이면 「상대가 죽었는가, 아니면 내 눈에만 보이지 않는가」라는 질문에
  안전하게 자동으로 답할 방법이 없습니다.

mariaduet의 두 노드는 서로의 복제 원본입니다. 기본 구성에서는 양쪽에서 쓰기를
받습니다. 읽기 전용으로 시작하면 운영자가 앱 쓰기를 허용할 쪽을 선택할 수 있습니다.
자동 승격은 없습니다.

[중복 키 실험](test/results/replication-modes.md#한국어)에서 한 모드는 두 행이
달라도 복제를 계속했고 다른 모드는 키 20의 충돌로 이후 변경까지 멈췄습니다.
쓰기 서버를 한 대만 둘 때는 양쪽을 `--read-only`로 시작한 다음
[필수 테이블](test/results/verify-scope.md#한국어)을 대조하고 한쪽만 여세요.

## 빠른 시작

처음에는 실제 계정과 데이터가 없는 시험용 노드 두 대를 사용하세요. [설치와 롤백](https://github.com/fjvbn2003/duet-lab/blob/main/docs/deployment.ko.md)에서 검증한 클라이언트를 준비하는 방법을 확인하세요. 도구를 이전 버전으로 돌려도 엔진 데이터는 복원되지 않습니다.

포트는 기본적으로 `127.0.0.1`에만 게시됩니다. 두 서버를 연결할 때는 아래 예시 주소를
서로 통신할 수 있는 각 서버의 사설망 주소로 바꾸세요. [포트와 업그레이드](docs/operations.ko.md#포트-설정)

이 예제는 양쪽에 쓰기를 허용합니다. 같은 키에 대한 양쪽 변경을 피하려면
[쓰기 서버 한 대만 열기](docs/operations.ko.md#one-application-writer)를 먼저 보세요.

두 서버 모두에 Podman이나 Docker, Python 3.6 이상, 그리고 MariaDB 이미지가
있어야 합니다. Podman은 5.8.2로, Docker는 29.7.2로 실측했습니다. CI에서는
Podman 4.9.3과 리눅스의 Docker 28.0.4로 쟀습니다. Quadlet은
Podman 문서에 따르면 4.4 이상이 필요합니다. 외부와 끊긴 서버에서는
`podman load -i mariadb.tar`로 이미지를 넣습니다. 상대 서버에서 3306 포트에 닿을
수 있어야 하며, 회선을 건너는 것은 그 포트 하나뿐입니다.

mariaduet은 따로 지정하지 않으면 Podman을 씁니다. Docker를 쓰려면
`--runtime docker`를 주거나 `MARIADUET_RUNTIME=docker`를 설정합니다. Docker
Desktop만 설치한 Mac처럼 Docker는 있고 Podman은 없는 호스트에서는 mariaduet이
알아서 Docker를 고릅니다.

```sh
(umask 077; set -C; bin/mariaduet secret > duet.secret)  # 한 번만 생성하고 두 서버에 안전하게 배포

# 서버 1 에서 (새 쌍의 첫 번째 노드)
bin/mariaduet up --node-id 1 --peer 192.0.2.12 \
  --publish 192.0.2.11:3306:3306 --secret-file duet.secret --data /srv/mariaduet --first
# 서버 2 에서
bin/mariaduet up --node-id 2 --peer 192.0.2.11 \
  --publish 192.0.2.12:3306:3306 --secret-file duet.secret --data /srv/mariaduet

bin/mariaduet status
bin/mariaduet verify
bin/mariaduet version
```

`--first`는 새 쌍을 만들 때 한 번만 씁니다. 서버 1이 빈 디스크로 돌아왔다면 같은
명령을 `--first` 없이 실행하세요. 그러면 서버 2에서 데이터를 복사합니다.

`--data /srv/mariaduet`는 데이터를 호스트의 디렉터리에 둡니다. 이 옵션을 주지
않으면 데이터는 이름 있는 볼륨(`mariaduet-data`)에 들어갑니다. 같은 순서를 명령마다
받은 응답과 함께 보여 주고, 서버나 회선이 죽었을 때 할 일까지 적은 안내는
[examples/README.md](examples/README.md)에 있습니다.

```text
$ bin/mariaduet status
this node                          id 1, MariaDB 11.8.10-MariaDB-ubu2404-log, on conflict: continue
peer                               id 2, MariaDB 11.8.10-MariaDB-ubu2404-log, on conflict: continue
this node pulls from the peer      IO Yes, SQL Yes, 0 s behind
the peer pulls from this node      IO Yes, SQL Yes, 0 s behind
a write here reaches the peer      4 ms
this node has the peer's writes    yes (checked in 1 ms)
HEALTHY
$ bin/mariaduet verify
IDENTICAL: 1 tables, 2 rows
```

같은 노드에서 상대 노드로 가는 회선을 끊고 12초 뒤에 받은 출력은 다음과
같습니다(종료 코드 1).

```text
this node                          id 1, MariaDB 11.8.10-MariaDB-ubu2404-log, on conflict: continue
peer                               UNREACHABLE (ERROR 2005 (HY000): Unknown server host 'md-b' (-2))   <--
this node pulls from the peer      IO Connecting, SQL Yes   <--
    Last_IO_Error: error reconnecting to master 'mariaduet@md-b:3306' - retry-time: 2  maximum-retries: 0  message: Unknown server host 'md-b' (-2)
DEGRADED
```

두 출력 모두 arm64 Docker 호스트의 시험 장치에서 받은
것입니다([`test/results/dev-arm64-docker-extra.log`](test/results/dev-arm64-docker-extra.log)).
이 장치에서 두 노드는 한 기계 안에 있는 `md-a`, `md-b`라는 컨테이너입니다. 따라서
위의 4 ms는 실제 서버 두 대 사이의 네트워크에서 나올 값이 아닙니다.

`up`은 무작위 root 비밀번호를 `~/.config/mariaduet/mariaduet/`에 쓰고, 그
디렉터리를 컨테이너에 마운트합니다. 노드에서 root 세션을 열려면 다음과 같이
합니다.

```sh
podman exec -it mariaduet mariadb --defaults-extra-file=/etc/mariaduet/local.cnf
# Docker 를 쓴다면: docker exec -it mariaduet mariadb --defaults-extra-file=/etc/mariaduet/local.cnf
```

데이터베이스와 테이블, 애플리케이션 계정은 어느 노드에서 만들어도 됩니다. 만든
것은 상대 노드로 복제됩니다. 애플리케이션은 원하는 노드의 3306 포트에 접속하면
됩니다. 애플리케이션이 어느 노드인지 신경 쓰지 않게 하려면 앞에 가상 IP나 로드
밸런서를 두십시오. 어느 노드가 쓰기를 받는지는
[`mariaduet serve`](docs/routing.ko.md)가 알려 줍니다.

<a id="systemd-로-띄우기-rootless-podman"></a>

### rootless Podman 컨테이너를 systemd로 시작하기

이 방식은 x86_64 Podman 호스트에서만 실측했습니다(시나리오 t10). 호스트에
Podman과 systemd가 있어야 하므로 Docker나 macOS에는 해당하지 않습니다.

```sh
bin/mariaduet quadlet --node-id 2 --peer 192.0.2.11 \
  --publish 192.0.2.12:3306:3306 --secret-file duet.secret --data /srv/mariaduet
systemctl --user daemon-reload
systemctl --user start mariaduet
bin/mariaduet join                 # 한 번만 실행합니다. 복제 설정은 데이터 디렉터리에 저장됩니다
loginctl enable-linger "$USER"     # 이 설정이 없으면 로그아웃할 때 컨테이너가 멈춥니다
```

## 운영 상태 확인

설정이 끝나면 주기적인 점검에는 읽기 전용 `check`를 사용합니다.
양방향 GTID 원본과 복제 스레드, 지연을 확인합니다. `status`는 두 노드의 식별 정보와 복제 상태가 정상일 때만 실제 쓰기를 시도합니다.
등록 오류 1045가 발생하면 [복제 계정 복구 절차](docs/operations.ko.md#replication-registration)를
확인하세요.

```sh
bin/mariaduet check --json
bin/mariaduet check --prometheus --max-lag-seconds 10
```

정상은 종료 코드 0, 이상 감지는 1입니다. 위 기준값은 예시입니다.
복사 전에 양쪽에서 `repair --keep 1 --dry-run --max-rows 50`으로 계획을 봅니다. 추가 고유 키, 외래 키, 트리거, 시스템 버전 관리, FLOAT 기본 키가 있는 테이블은 수동 검토가 필요합니다.

[`serve`](docs/routing.ko.md)로 로드 밸런서에 상태를 알릴 수 있습니다.
Duet Lab RC2에 든 mariaduet에는 이 명령이 없습니다.

[운영 가이드](docs/operations.ko.md)에서 지표와 복구 순서를 확인하거나
[Duet Lab](https://github.com/fjvbn2003/duet-lab/blob/main/README.ko.md)에서
`./duet-lab run mariadb --report replay.html`로 임시 노드 두 대의 통신 단절을 재현할 수 있습니다.

## 명령

모든 명령은 노드에서 실행하며, 그 노드의 컨테이너(`--name`, 기본값
`mariaduet`)를 대상으로 합니다.

| 명령 | 하는 일 |
|---|---|
| `secret` | `--secret-file`에 쓸 무작위 비밀값을 출력합니다. |
| `up --node-id N --peer HOST --secret-file F` | 이 노드의 컨테이너를 띄우고 상대 노드와 연결합니다. `--dry-run`을 주면 `podman run` 또는 `docker run` 명령줄만 출력합니다. |
| `quadlet ...` | 같은 컨테이너를 Podman Quadlet 유닛으로 써 줍니다. |
| `join [--first]` | 실행 중인 노드에 복제를 설정합니다. 빈 노드는 먼저 상대 노드에서 채웁니다. 상대 노드에 닿지 못하는 빈 노드는 연결을 거부합니다. 다만 `--first`로 새 쌍의 첫 번째 노드임을 알려 주면 빈 채로 시작합니다. 이때 상대 노드가 응답하고 데이터를 갖고 있으면 거부합니다. [상대 노드가 이미 적용한 것보다 오래된 데이터](docs/operations.ko.md#restoring-a-node-from-a-backup)를 가진 노드도 거부합니다. [바꾼 공유 비밀](docs/operations.ko.md#changing-the-shared-secret)도 저장합니다. |
| `down` | 컨테이너를 지웁니다. 데이터와 설정은 남습니다. |
| `check [--json] [--max-lag-seconds N]` | 읽기 전용 복제 상태 점검. `--prometheus` 출력도 지원합니다. |
| `serve [--writer 1/2/none] [--listen HOST:PORT]` | [로드 밸런서](docs/routing.ko.md)를 위한 읽기 전용 HTTP 검사. `/writer`, `/ready`, `/health`, `/state`에 답합니다. |
| `status` | 두 방향의 복제가 모두 돌고 있는지, 이 노드에 쓴 내용이 상대 노드에 적용되기까지 얼마나 걸리는지, 상대 노드가 쓴 내용을 이 노드가 모두 적용했는지를 알려 줍니다. 종료 코드는 정상이면 0, 문제가 있으면 1입니다. |
| `verify [--database D] [--require-table D.T]` | 기본 테이블과, 시스템 버전 관리 테이블의 현재 행을 비교합니다. 같은 경우 0, 차이 1, 비교 범위를 확인할 수 없으면 2. [필수 테이블 설정](docs/operations.ko.md#필수-테이블-검증). `--json`, `--wait N`. |
| `repair --keep N [--dry-run] [--max-rows N]` | 두 노드가 같아지도록 상대 노드에서 행을 복사해 옵니다. 아래 설명을 보십시오. 두 노드에서 모두 실행합니다. |
| `resume [--skip] [--wait N]` | 충돌 때문에 멈춘 복제를 다시 시작하고, 상대 노드가 그때까지 쓴 내용을 이 노드가 모두 적용할 때까지 기다립니다(기본 60초). 상대 노드에 연결할 수 있어야 합니다. 종료 코드는 다시 돌면 0, 아니면 1입니다. |
| `version` | mariaduet과 Python, 런타임의 버전을 출력하고, 이 노드의 컨테이너가 있으면 이미지 이름과 id, digest, MariaDB 서버 버전까지 출력합니다. `--version`은 도구 버전만 출력합니다. |

`up`과 `quadlet`은 이 밖에 `--data`(이름 있는 볼륨 또는 호스트 디렉터리),
`--publish`(기본값 `127.0.0.1:3306:3306`), `--network`, `--image`, `--conf`,
`--on-conflict continue|stop`, `--net-timeout`, 그리고 `mariadbd`에 그대로
넘기는 `--server-arg`를 받습니다. 컨테이너를 다루는 모든 명령은
`--runtime podman|docker`를 받습니다.

## 양쪽이 같은 행을 바꾸면 어떻게 되는가

`test/scenarios.sh`의 t03과 t04에서 실측했습니다. 회선을 끊고, 양쪽을 바꾸고,
회선을 다시 이었습니다. 결과는 두 시험 호스트에서 같았습니다.

| 분할 중에 일어난 일 | `--on-conflict continue` (기본값) | `--on-conflict stop` |
|---|---|---|
| 양쪽이 같은 키를 넣었습니다 | **각 노드가 상대 노드의 행을 갖습니다** | 두 노드 모두에서 복제가 멈춥니다(오류 1062) |
| 양쪽이 같은 행을 고쳤습니다 | **각 노드가 상대 노드의 행을 갖습니다** | **각 노드가 상대 노드의 행을 갖습니다**. 아무것도 멈추지 않습니다 |
| A가 지우고 B가 고쳤습니다 | 양쪽에서 사라집니다 | A에서 복제가 멈춥니다(오류 1032). B는 삭제를 적용하고 계속 돕니다 |
| 양쪽이 지웠습니다 | 양쪽에서 사라집니다 | 두 노드 모두에서 복제가 멈춥니다(오류 1032) |
| 한쪽만 행을 건드렸습니다 | 상대 노드에 도착합니다 | `resume`을 실행할 때까지, 멈춘 충돌 뒤에서 기다립니다 |
| 양쪽이 같은 이름의 테이블을 만들었습니다 | `resume --skip`을 실행할 때까지 두 노드 모두에서 복제가 멈춥니다 | 왼쪽 칸과 같습니다 |

`stop`은 양쪽이 같은 행을 고친 경우를 막아 주지 못하고, 양쪽이 지운 행에서는
오히려 멈춥니다. 그래서 `continue`가 기본값입니다. `continue`에서는 행 충돌
때문에 복제가 멈추는 일이 없고, 서로 다르게 남는 행은 양쪽이 넣었거나 고친
행뿐입니다. `verify`는 정확히 그 행들을 보여 줍니다.

표의 마지막 줄은 MariaDB의 기본 동작이 아니라 mariaduet이 그렇게 만든
것입니다. 서버 기본값(`slave_ddl_exec_mode=IDEMPOTENT`)으로 같은 시험을 하면
복제가 멈추지 않았습니다. `status`는 HEALTHY라고 답했는데, 각 노드는 그
테이블의 상대 노드 쪽 정의를 갖고 있었고, 노드가 자기 테이블에 넣어 둔 행은
사라져 있었습니다. 그래서 mariaduet은 서버를 언제나
`--slave-ddl-exec-mode=STRICT`로 띄웁니다
([자세한 내용](docs/design.md#schema-ddl-conflicts)).

### repair

`mariaduet verify`는 테이블별 차이와 해당 기본 키의 일부를 출력합니다.
키의 실제 값은 두 서버에서 따로 조회하고 앱의 요청 기록과 비교하세요. 양쪽에서
`SET n = n - 1`을 각각 실행한 경우 행이 같아도 차감이 한 번만 반영됐을 수 있습니다.

1. 두 노드의 쓰기를 멈추고 양쪽 사본을 보존하세요. `mariaduet repair --keep N`의
   N은 지금 보관할 행을 가진 노드의 ID입니다. 충돌 후에는 노드 1에 노드 2에서
   쓴 값이 남아 있을 수 있습니다. 행마다 기준 노드가 다르면 일괄 적용을 멈추세요.
2. 두 노드에서 같은 N을 지정하고 `--dry-run`으로 각 서버가 가져올 행 수를 확인하세요.
   `--max-rows`는 실행한 서버에 복사할 전체 행 수를 제한합니다. 복사할 행이 있으면
   미리보기의 종료 코드는 1입니다. 거부 사유가 없는지 출력까지 읽으세요.
3. 누락된 행을 채우면 삭제했던 행이 다시 생길 수 있습니다. 행이 다르면 선택한 값으로
   덮어씁니다. 그대로 진행해도 되는지 확인한 뒤에만 두 서버에 같은 기준을 적용하세요.
   `repair`는 실행한 서버에만 쓰고 이 변경을 상대에게 복제하지 않습니다.
4. 복제 경로에 문제가 있으면 먼저 복구하세요. `--force`는 복제 상태 검사를 건너뜁니다.
   두 번 비교하는 사이에 변경이 감지되면 복사를 시작하지 않습니다. 복사한 행은 다시
   읽어 확인합니다. 다른 쪽에서 처리할 행이 남아 있어도 종료 코드가 1일 수 있으니
   양쪽 작업 뒤에 `verify`와 앱의 거래 내역을 다시 확인하세요.

## 장애 시나리오

`test/scenarios.sh`를 두 호스트에서 한 번씩 실행했습니다. x86_64의 rootless
Podman 5.8.2에서는 73개가 통과하고 0개가 실패했습니다. arm64의 Docker
29.7.2에서는 68개가 통과하고 0개가 실패했으며, Quadlet 시나리오(검사 5개)는
건너뛰었습니다. 두 노드가 한 기계 안의 컨테이너였으므로, 아래 시간에는 실제
네트워크 지연이 들어 있지 않습니다. 각 수치의 뜻은
[docs/scenarios.md](docs/scenarios.md)에, 전체 출력은
[test/results/](test/results/README.md)에 있습니다.

x86_64 열은 2026-12-10T19:35:47Z에 시작한 실행이고, 지금의 `resume`(커밋
2b26745)으로 쟀습니다. 재는 동안 그 호스트에서 다른 시험은 돌지 않았습니다.
arm64 열은 2026-12-10T18:11:36Z에 시작한 실행이고, 처음 공개한 커밋(6b6726e)으로
쟀습니다. 처음 공개한 커밋으로 잰 x86_64 실행도 같은 검사 73개를 통과했지만, 전체
8분 가운데 약 4분 동안 같은 가상 머신에서 다른 시험과 함께 돌았기 때문에 그
실행의 시간값은 쓰지 않습니다
([docs/scenarios.md](docs/scenarios.md#earlier-runs)). 모든 실행과, 같은 시나리오를
CI에서 Podman 4.9.3과 리눅스의 Docker 28.0.4로 돌린 결과는 아래
[실측 환경](#실측-환경)에 있습니다.

| | 시나리오 | x86_64, Podman | arm64, Docker |
|---|---|---|---|
| | 두 노드를 띄워 연결하기까지 걸린 시간입니다 | 23755 ms | 15037 ms |
| t01 | 양방향 기본 복제입니다. 수치는 `status`의 카나리 시간, 곧 이 노드에 쓴 뒤 상대 노드에 적용되기까지 걸린 시간입니다 | 12~15 ms | 3~7 ms |
| t01 | A에서 한 행짜리 커밋을 2000번 했습니다. 수치는 A에서 걸린 시간과, 그 뒤 전부가 B에 도착하기까지 걸린 시간입니다 | 19325 ms, 그 뒤 274 ms | 1580 ms, 그 뒤 142 ms |
| t02 | 회선을 끊고 양쪽에 서로 다른 행을 200개씩 썼습니다. 수치는 회선을 이은 뒤 양쪽이 따라잡기까지 걸린 시간입니다 | 2572 ms | 626 ms |
| t03 | 회선을 끊고 양쪽에서 같은 행을 바꿨습니다(`continue`). 복제는 계속 돌았고, `verify`가 뒤바뀐 행 2개를 찾았으며, 두 노드에서 `repair`를 실행하자 두 노드가 같아졌습니다 | 검사 16개가 통과했습니다 | 검사 16개가 통과했습니다 |
| t04 | 같은 일을 `stop`으로 했습니다. 복제는 첫 충돌에서 멈췄고 `resume`으로 다시 돌았습니다. 양쪽이 같은 행을 고친 경우만 따로 만들었을 때는 복제가 멈추지 않았습니다 | 검사 15개가 통과했습니다 | 검사 15개가 통과했습니다 |
| t05 | B를 멈추고 A 혼자 500번 썼습니다. 수치는 B를 다시 띄운 뒤 B가 전부 갖기까지 걸린 시간입니다 | 3164 ms | 1709 ms |
| t06 | 다른 노드에 있는 클라이언트가 A에 쓰는 도중에 A를 SIGKILL로 죽였습니다. 수치는 응답을 받은 쓰기 가운데 나중에 어느 한 노드에라도 없던 행의 수입니다 | 201개 가운데 0개입니다 | 1308개 가운데 0개입니다 |
| t06 | A를 다시 띄운 뒤 두 노드가 같아지기까지 걸린 시간입니다 | 1794 ms (201행) | 1119 ms (1308행) |
| t07 | B가 디스크를 잃었습니다. A에 닿지 못하는 빈 B는 연결을 거부했고, 회선을 이은 뒤 `join`이 B를 다시 채웠습니다(50000행 테이블 하나와 계정 하나). 수치는 `join`에 걸린 시간입니다 | 2694 ms | 1440 ms |
| t08 | 양쪽이 쓰는 동안 회선을 75초 끊었습니다. 수치는 회선을 이은 뒤 양쪽이 따라잡기까지 걸린 시간입니다 | 2230 ms | 1882 ms |
| t09 | 두 노드에서 동시에 한 행짜리 커밋을 3000번씩 했습니다. 수치는 각 노드에서 걸린 시간과, 그 뒤 양쪽이 6000행을 모두 갖기까지 걸린 시간입니다 | A는 40774 ms, B는 40819 ms, 그 뒤 902 ms | A는 4113 ms, B는 4122 ms, 그 뒤 454 ms |
| t10 | 생성한 Quadlet 유닛으로 systemd가 B를 띄웠습니다 | 검사 5개가 통과했습니다 | Podman이 필요하므로 건너뛰었습니다 |

커밋 속도에 묶인 수치는 두 호스트 사이에 크게 차이가 납니다. mariaduet은
`sync_binlog=1`을 쓰므로 커밋마다 디스크를 기다립니다. 그래서 두 호스트의 저장
장치 차이가 원인일 가능성이 큽니다. 다만 두 실행은 런타임과 CPU 아키텍처도 함께
달랐으므로, 이 결과만으로는 어느 쪽이 원인인지 가를 수 없습니다. 수치는 모두 한 번
잰 값입니다. arm64 호스트에서는 같은 단계가 앞선 실행에서 세 배 걸린 적이 있습니다
([docs/scenarios.md](docs/scenarios.md#what-differed-between-the-two-hosts)).

## 실측 환경

**복제 지연 그래프가 끊기면 0으로 채워도 될까요?** [Ubuntu 시험](test/results/ubuntu/two-guest.json)에서
통신을 끊기 전에는 `lag_seconds`가 0이었습니다. 통신을 끊자 이 항목이 응답에서
사라졌습니다. 그때 A는 `v2`, B는 `v1`을 돌려줬습니다. 그래프의 빈 곳을 0으로 채우면
복제가 멈춘 시간을 놓칩니다.

[재부팅 시험](test/results/ubuntu/rolling-reboot.json)에서는 B를 먼저, 그다음 A를 재부팅했습니다.
두 번 모두 직전에 저장한 행을 양쪽에서 읽은 다음 새 행을 넣었습니다.

mariaduet 0.1.0을 잰 실행입니다. 한 줄이 실행 한 번이고, 실행마다 한 번씩만
돌렸습니다. 로그 머리줄은 시험 스크립트가 직접 찍습니다.

| 시작(UTC) | 호스트 | 런타임 | MariaDB | 실행한 것 | 결과 | 로그 |
|---|---|---|---|---|---|---|
| 2026-12-10T18:11:39Z | x86_64 가상 머신, Rocky Linux 9.8, 커널 5.14.0-687.10.1.el9_8.0.1, CPU 2개 | Podman 5.8.2, rootless | 서버 11.8.10, 이미지 `docker.io/library/mariadb:11.8`, id `sha256:d7d3f42ec59a…`, linux/amd64 | `test/scenarios.sh`, t01~t10 | 통과 73, 실패 0, 469초(그 가운데 약 4분은 같은 호스트의 다른 시험과 함께 돌았습니다) | [scenarios](test/results/0.1.0-x86_64-podman-scenarios.log) |
| 2026-12-10T18:19:29Z | 위와 같음 | 위와 같음 | 위와 같음 | `test/walkthrough.sh` | 끝까지 실행 | [walkthrough](test/results/0.1.0-x86_64-podman-walkthrough.log) |
| 2026-12-10T18:21:04Z | 위와 같음, SELinux enforcing | 위와 같음 | 위와 같음 | `test/hostdir.sh`(데이터를 호스트 디렉터리에) | 통과 7, 실패 0 | [hostdir](test/results/0.1.0-x86_64-podman-hostdir.log) |
| 2026-12-10T18:11:36Z | arm64, macOS 26.5.2(Darwin 25.5.0), CPU 10개 | Docker Desktop, 엔진 29.7.2, 리눅스 VM 커널 7.0.12-linuxkit | 서버 11.8.10, 같은 태그, id `sha256:f9c8e1499321…`, linux/arm64 | `test/scenarios.sh`, t01~t09(t10 건너뜀) | 통과 68, 실패 0, 308초 | [scenarios](test/results/0.1.0-arm64-docker-scenarios.log) |
| 2026-12-10T18:16:46Z | 위와 같음 | 위와 같음 | 위와 같음 | `test/walkthrough.sh` | 끝까지 실행 | [walkthrough](test/results/0.1.0-arm64-docker-walkthrough.log) |
| 2026-12-10T18:18:04Z | 위와 같음 | 위와 같음 | 위와 같음 | `test/hostdir.sh` | 통과 7, 실패 0 | [hostdir](test/results/0.1.0-arm64-docker-hostdir.log) |
| 2026-12-10T19:13:27Z | GitHub Actions 러너 `ubuntu-24.04`: x86_64, Ubuntu 24.04.5 LTS, 커널 7.0.0-1020-azure, CPU 4개 | Podman 4.9.3, rootless(netavark 1.4.0, aardvark-dns 1.4.0) | 서버 11.8.10, 같은 태그, id `sha256:d7d3f42ec59a…`, linux/amd64 | `test/scenarios.sh`, t01~t10, CI 실행 48625530237 | 통과 73, 실패 0, 496초 | [scenarios](test/results/ci-48625530237-podman-scenarios.log) |
| 2026-12-10T19:13:28Z | 같은 종류의 러너, 커널 7.0.0-1020-azure | Docker 28.0.4 | 위와 같음 | `test/scenarios.sh`, t01~t09(t10 건너뜀), 같은 CI 실행 | 통과 68, 실패 0, 349초 | [scenarios](test/results/ci-48625530237-docker-scenarios.log) |
| 2026-12-10T19:13:45Z | arm64, macOS 26.5.2, 위의 Mac과 같음 | Docker Desktop, 엔진 29.7.2 | 위의 Mac과 같음 | `test/scenarios.sh`, t01~t09(t10 건너뜀) | 통과 68, 실패 0, 264초 | [scenarios](test/results/fix-arm64-docker-scenarios.log) |

| 2026-12-10T19:35:47Z | x86_64 가상 머신, Rocky Linux 9.8, 첫 줄과 같음 | Podman 5.8.2, rootless | 첫 줄과 같음 | `test/scenarios.sh`, t01~t10 | 통과 73, 실패 0, 423초 | [scenarios](test/results/fix-x86_64-podman-scenarios.log) |
| 2026-12-10T19:43:12Z | 위와 같음 | 위와 같음 | 위와 같음 | `test/hostdir.sh` | 통과 7, 실패 0 | [hostdir](test/results/fix-x86_64-podman-hostdir.log) |

위의 여섯 줄은 처음 공개한 커밋(6b6726e)으로 잰 것입니다. 그 커밋의 첫 CI
실행은 Podman
4.9.3에서 검사 73개 가운데 3개가 실패했습니다. 상대 노드로 새 연결을 맺는 데
0.5초가 넘게 걸리는 곳에서는, `resume`이 멈춘 원인이 된 변경을 적용하기도 전에
성공했다고 보고했기 때문입니다. 그 뒤 `resume`과 시나리오를 고쳤고, 아래 다섯
줄은 고친 코드(3268b65, 그 뒤의 커밋은 문서와 저장한 로그만 바꿉니다)로 잰
것입니다. x86_64 호스트에서 마지막 두 번을 재는 동안 그 기계에서 다른 시험은
돌지 않았습니다. 이를 보여 주는 표본은
[그 실행의 기록](test/results/fix-x86_64-podman-notes.txt)에 있습니다. 표의 첫
줄을 재는 동안에는 18:11:38Z부터 18:15:42Z까지 다른 시험이 함께 돌았고, 그래서
이 문서는 그 실행의 시간값을 쓰지 않습니다. 실패한
실행과 러너에서 잰 값, 고친 내용은
[docs/scenarios.md](docs/scenarios.md#the-ci-runner)에 있습니다.

두 호스트는 같은 인덱스 digest
(`sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24`)로
이미지를 받았습니다. id와 digest 전체는 로그 머리줄에 있고, 앞선 실행까지 포함한
로그 목록은 [test/results/README.md](test/results/README.md)에 있습니다.

내 노드가 무엇으로 돌고 있는지는 다음 명령으로 확인합니다.

```text
$ bin/mariaduet version
mariaduet 0.1.0
python    3.9.25
runtime   podman version 5.8.2
container md-a
image     docker.io/library/mariadb:11.8
image id  sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d
digest    docker.io/library/mariadb@sha256:18a884978dccdcf201eafc7a38d0ca86fec6d37000abf68da951337e1abb4529
digest    docker.io/library/mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24
server    MariaDB 11.8.10-MariaDB-ubu2404-log
```

위 출력은 x86_64 실행의 t01에서 받은 것이며, 그 장치에서 노드의 컨테이너 이름은
`md-a`입니다.

## 알려진 한계

- **쓰기 노드를 직접 격리하세요.** `serve`가 로드 밸런서에 상태를 알려도 이미 열린
  연결이나 직접 접속은 남을 수 있습니다. [라우팅 안내](docs/routing.ko.md)의
  HAProxy 예시는 한 장비의 두 컨테이너에서 시험했습니다. keepalived와 systemd 예시는
  실행하지 않았습니다.
- **충돌 기록이 없습니다.** 덮어쓰기 전에 두 사본을 모두 보관하세요.
- **지운 행이 되살아날 수 있습니다.** `repair`는 아무것도 지우지 않으므로, 한쪽은
  지웠고 다른 쪽에는 남아 있는 행은 결국 양쪽에 생깁니다.
- **테이블에 기본 키가 있어야 합니다.** 기본 키가 없으면 `verify`는 테이블이
  다르다는 사실만 알려 줄 수 있고, `repair`는 그 테이블을 건너뜁니다. 빈 노드를
  채울 때 이런 테이블의 FLOAT 값은 여섯 자리로 반올림되며, `join`이 이를
  경고합니다.
- **시스템 버전 관리 테이블**은 `verify`가 현재 행만 비교하고 `repair`가 거부하며,
  빈 노드를 채울 때 이력은 복사되지 않습니다. **시퀀스**는 비교하지 않습니다.
- **스키마 변경은 조율하지 않습니다.** DDL은 복제가 정상일 때 한 노드에서만
  실행하십시오. 양쪽에서 같은 이름으로 테이블을 만들면 복제가 멈춥니다.
  `resume --skip`으로 복제를 다시 돌릴 수 있지만, 두 정의는 그 뒤에도 서로
  다릅니다. 그 밖의 스키마 충돌은 미실측입니다.
- **기본 키가 아닌 유니크 키**도 기본 키와 마찬가지로 두 노드 사이에서 충돌할 수
  있습니다. 이것은 행 이벤트가 적용되는 방식에서 예상한 내용이며 미실측입니다.
  `auto_increment` 열은 안전합니다. 한 노드는 홀수를, 다른 노드는 짝수를 쓰기
  때문이며, t01과 t07에서 실측했습니다.
- **`verify`와 `repair`는 테이블 전체를 읽고**, 서로 다른 테이블의 키를 메모리에
  올려 둡니다. 시나리오에 쓴 크기(최대 50000행)를 넘는 테이블은 미실측입니다.
- **트리거**는 `repair`가 쓰는 행에서도 실행됩니다. **이벤트**는 노드를 다시 채운
  뒤에 양쪽 노드에 모두 있게 되므로, 양쪽에서 이벤트 스케줄러를 켜면 두 번
  실행됩니다. 두 가지 모두 도구가 데이터를 복사하는 방식에서 나오는 결과이며
  미실측입니다.
- **상대 노드가 바이너리 로그를 보관하는 기간보다 오래 떨어져 있던 노드**는
  따라잡지 못합니다. 보관 기간은 `binlog_expire_logs_seconds`이고, MariaDB
  11.8.10의 기본값은 864000초(10일)입니다. 이런 노드는 데이터 볼륨을 지우고
  `up`을 다시 실행하십시오. 그러면 상대 노드에서 다시 채워집니다. 다시 채우는
  과정은 t07에서 실측했고, 보관 기간을 넘긴 경우는 미실측입니다.
- **추가 검증이 필요한 범위**는 전원 차단, MariaDB 11.8.10 이외의 버전,
  MySQL, `--no-tls`, 더 큰 테이블, 시계 차이, macOS의 Podman과 arm64의
  Quadlet입니다. [시험 범위](docs/two-host-test.md)를 참고하십시오.

## 개발

```sh
make lint     # 도구와 시험 스크립트의 문법 검사
make test     # 이 기계에서 컨테이너 두 개로 장애 시나리오 전체 실행
```

규칙과 시험 구성은 [CONTRIBUTING.md](CONTRIBUTING.md)(영어)에 있습니다. 빌드 단계도,
설치할 것도 없습니다. `bin/mariaduet` 파일 하나가 도구 전체입니다.

## 관련 프로젝트

서비스 노드는 두 대입니다. 자동 승격은 없습니다. 쓰기 역할을 바꿀 때는 기존 쓰기 경로가 차단됐는지 먼저 확인하세요.

[두 VM 시험 결과](test/results/operations.md)

[백업 복원 실험](https://fjvbn2003.github.io/duet-lab/recovery.html?engine=mariadb&lang=ko) · [기존 방식과 비교](https://fjvbn2003.github.io/duet-lab/compare.html?tool=mariaduet&lang=ko) · [도구 안내](https://fjvbn2003.github.io/duet-lab/tools.html?tool=mariaduet&lang=ko) · [복구 사례 12개](https://fjvbn2003.github.io/duet-lab/cases/ko/)

같은 시리즈의 두 노드 도구: [pgduet](https://github.com/fjvbn2003/pgduet/blob/main/README.ko.md) (PostgreSQL) · [valkeyduet](https://github.com/fjvbn2003/valkeyduet/blob/main/README.ko.md) (Valkey) · [clickduet](https://github.com/fjvbn2003/clickduet/blob/main/README.ko.md) (ClickHouse) · [etcdduet](https://github.com/fjvbn2003/etcdduet/blob/main/README.ko.md) (etcd) · [weedduet](https://github.com/fjvbn2003/weedduet/blob/main/README.ko.md) (SeaweedFS) · [sqliteduet](https://github.com/fjvbn2003/sqliteduet/blob/main/README.ko.md) (SQLite) · [couchduet](https://github.com/fjvbn2003/couchduet/blob/main/README.ko.md) (CouchDB) · [natsduet](https://github.com/fjvbn2003/natsduet/blob/main/README.ko.md) (NATS JetStream) · [s3duet](https://github.com/fjvbn2003/s3duet/blob/main/README.ko.md) (S3) · [ociduet](https://github.com/fjvbn2003/ociduet/blob/main/README.ko.md) (OCI 이미지) · [gitduet](https://github.com/fjvbn2003/gitduet/blob/main/README.ko.md) (Git). [Duet Lab](https://github.com/fjvbn2003/duet-lab/blob/main/README.ko.md)에서 전체 도구를 비교하고 오프라인 묶음을 받을 수 있습니다.

[문제 제보와 시험 결과 공유](https://github.com/fjvbn2003/mariaduet/issues/new/choose) · [브랜치 전략](BRANCHING.md#한국어) · [비공개 보안 제보](SECURITY.md)
