# 클라이언트를 쓰기 서버로 보내기

[English](routing.md) · [쓰기 서버 한 대만 열기](operations.ko.md#one-application-writer) · [모니터링](operations.ko.md) · [처음으로](../README.ko.md)

앱이 주문을 보낼 수 있는 곳을 고를 때는 두 서버의 `/writer`를 확인합니다.
운영자가 A만 허용했다면 A에서 200, B에서 503을 기대합니다. **둘 다 503이면
쓰기를 멈추세요.** [B를 여는 순서](operations.ko.md#운영자-승인과-전환)는 따로 있습니다.
`mariaduet serve`는 상태를 읽어 알려 줍니다. DB 설정이나 연결을 바꾸지 않습니다.

## 두 서버가 돌아와도 쓰기를 닫아 둘 때

이 문서 아래의 [HAProxy 설정](#haproxy)은 서버가 알려 준 역할을 따라갑니다.
**앱을 다시 열 때 별도 승인이 필요하다면** [Duet Lab의 승인 실습](https://github.com/fjvbn2003/duet-lab/blob/957ee88004d012a9788ded8b22fd4506c4ae1f8b/examples/approved_route/README.ko.md)을 먼저 해 보세요.
대상은 A 한 곳입니다. 검사에 실패하면 연결을 끊고 B로 넘기지 않습니다.
두 서버가 다시 정상이어도 운영자가 확인할 때까지 `HELD`가 유지됩니다.

운영자가 A만 쓰도록 선택한 상태를 연습합니다. 두 `serve`가 같은 `--writer 1`을 사용해야 합니다.
A는 `/writer`에 200, 읽기 전용 B는 503과 `no: not_selected read_only`를 돌려줘야 합니다.
B의 응답이 다르면 쓰기 차단과 앱 권한부터 확인하세요. 양쪽 `/health`도 통과해야 합니다.

안내에 따라 HAProxy 3.2.31과 Lua 5.4.9를 준비한 뒤 Duet Lab의 최상위 폴더에서
아래 명령을 실행하세요. 첫 명령은 로컬에서 응답을 흉내 냅니다. 61초 전의 승인
번호가 거절되는지, 열려 있던 연결이 끊기는지 확인합니다. 다음 명령은
설명용 주소로 설정만 출력합니다.

```sh
python3 -B examples/approved_route/rehearse.py mariaduet A --expiry --lang ko
python3 -B examples/approved_route/config.py mariaduet A --a 192.0.2.11 --b 192.0.2.12
```

한쪽만 점검해도 이 경로는 중단됩니다. 프록시를 우회하는 직접 접속은 따로 막아야 합니다.

## 라우팅은 격리가 아닙니다

> - **이전 쓰기 서버를 먼저 닫거나 격리하세요.** 응답이 없다고 서버가 멈췄다고 볼 수는 없습니다.
>   `up`과 `serve`의 기본 설정으로는 서로 통신할 수 없어도 양쪽 모두 200을 답할 수 있습니다.
> - 로드 밸런서가 503을 보고 서버를 제외해도 DB에 직접 연결할 수 있습니다. 앱 계정이
>   쓰기 서버 외의 주소에 접속하지 못하게 막고 `READ ONLY ADMIN` 권한도 빼세요.
> - **이미 열린 세션은 누군가 끊을 때까지 남습니다.** 로드 밸런서가 끊어야 합니다
>   (HAProxy에서는 `on-marked-down shutdown-sessions`).
> - 응답은 보통 `--interval`만큼 지난 상태입니다. 이 노드에 대한 조회가 멈추면 조회를
>   포기할 때까지 마지막 응답이 남습니다. 그래도 `--stale-after`보다 오래 남지는
>   않습니다.
> - 방금 닫은 서버가 잠깐 200을 답할 수 있습니다. 그동안에도 일반 계정의 쓰기는 오류
>   1290으로 거절합니다.

## 실행하기

두 노드 모두 `up --read-only`로 시작했다고 가정합니다. 각 호스트에서 노드를
시작한 계정으로 실행합니다. 점검 중에는 양쪽의 쓰기 경로를 닫아 둡니다.

```sh
bin/mariaduet serve --writer none
```

다른 터미널에서 `curl -i http://127.0.0.1:8306/writer`를 실행해 503인지 확인합니다.
다른 장비의 로드 밸런서가 확인하려면 `serve`에 `--listen 192.0.2.11:8306`을
덧붙이세요. IP는 각 호스트의 실제 사설 주소로 바꿉니다.

로그인과 TLS가 없습니다. 이 포트에 닿는 사람은 누구나 상태를 볼 수 있습니다. 루프백이나
사설 주소를 쓰고 방화벽에서 로드 밸런서만 허용하세요. IPv6 주소는 `--listen '[::1]:8306'`처럼
대괄호로 묶습니다.

| 경로 | 200을 답하는 조건 | 그 밖에는 |
| --- | --- | --- |
| `/writer` | 이 노드가 일반 계정의 쓰기를 받는 상태입니다. 한 대만 쓸 때는 상대가 읽기 전용이라고 응답해야 합니다. `--writer`로 지정하면 해당 서버가 양쪽의 복제 검사도 통과해야 합니다. | 503 |
| `/ready` | 이 노드가 지연 한도 안에서 상대의 변경을 적용하거나, 한 대만 쓰는 구성에서 이 노드가 읽을 수 있는 쓰기 서버입니다. 조회용입니다. | 503 |
| `/health` | 두 노드의 `check`가 통과합니다. 한 대만 쓰는 구성에서는 둘 다 열리면 실패하고 `--writer`를 지정하면 그 배치도 확인합니다. 경보에 쓰세요. | 503 |
| `/state` | 항상 답합니다. 두 노드의 모드와 지연, 응답이 지난 시간, 모든 원인을 담은 JSON입니다. | |

`GET`, `HEAD`, `OPTIONS`의 상태 코드는 같습니다. 다른 경로는 404, 다른 메서드는 405, 8 KiB를
넘는 요청은 431, 5초 넘게 걸리는 요청은 408입니다. 동시에 64개까지 연결을 받고, 넘는 연결은
바로 닫습니다.

### 운영자가 정한 서버에만 연결하기

A가 쓰기를 받던 중에 누군가 B를 열었다고 합시다. B가 쓰기를 받을 수 있다는
사실만으로는 B에 마지막 주문이 들어왔는지 알 수 없습니다. 서버를 바꾸기 전에
[기존 연결과 주문부터 확인하세요](operations.ko.md#운영자-승인과-전환).

![A를 지정한 채 통신이 끊기거나 B만 열리면 양쪽 모두 503입니다. B를 지정하고 검사를 통과한 뒤에 B만 200입니다.](writer.ko.svg)

그림의 1과 2는 MariaDB의 `server_id`입니다. **두 서버에서 같은 번호를 지정**합니다.
세 번째 줄은 설정 실수의 예입니다. 두 번째 줄은 통신이 끊긴 사실을 점검 프로그램이
알아챈 뒤의 응답입니다. 끊긴 순간부터 바로 차단되는 것은 아닙니다.

1. 양쪽 모두 `up --read-only`로 시작하고 앱 연결을 막아 둡니다. 먼저 두 호스트에서
   `bin/mariaduet serve --writer none`을 실행하세요. 이미 `serve`를 실행 중이면
   기존 서비스의 실행 옵션을 바꾸고 재시작합니다. `none`을 쓰면 양쪽 `/writer`가 503을 답합니다.
   데이터베이스의 쓰기 설정은 그대로입니다.
2. 운영자가 A를 열고 양쪽에서 `bin/mariaduet check --writer 1 --json`을 확인합니다.
   실제 앱 계정으로 A만 쓸 수 있는지 시험합니다. 두 호스트에서 아래 구성을 씁니다.

   ```sh
   bin/mariaduet serve --writer 1
   ```

   다른 터미널에서 두 서버의 응답을 각각 확인합니다. `/state`에서 `expected_writer`는
   둘 다 `"1"`이어야 합니다. `/writer`는 A에서 200, B에서 503을 기대합니다.

   ```sh
   curl -sS http://127.0.0.1:8306/state
   curl -i http://127.0.0.1:8306/writer
   ```

3. B로 옮길 때는 앱 연결을 다시 차단하고 양쪽을 `--writer none`으로 둡니다.
   기존 세션을 끊고 A를 닫은 뒤, 복제 상태와 성공 응답을 받은 주문을 대조합니다.
   운영자가 B를 열고 두 곳에서 `check --writer 2`와 앱 권한을 확인한 뒤에만
   양쪽의 `serve`를 `--writer 2`로 바꿉니다. B만 200인지 확인하고 연결을 재개합니다.

`--writer`는 `check --writer`와 같은 복제 상태, 충돌 정책, 쓰기 권한 배치를
검사합니다. `--max-lag-seconds`를 지정하면 양방향 모두 그 이내여야 합니다.
이전 CLI에서 `serve --help`에 `--writer`가 보이지 않으면 먼저 같은 소스로
두 호스트를 업데이트하세요. Duet Lab RC2에 든 mariaduet에는 `serve` 명령이 없습니다.

### 서버가 응답하지 않을 때

한 대만 쓰는 구성에서 상대가 읽기 전용이라고 확인돼야 `/writer`가 200을 답합니다.
상대 조회가 실패하거나 결과가 `--stale-after`보다 오래되면 **기존 쓰기 서버도
503을 답합니다**. `serve`를 재시작해도 같습니다. 새로 열린 노드는 그 뒤에
시작한 상대 조회의 결과를 기다립니다.

통신이 돌아오고 조건이 맞으면 지정했던 서버가 다시 200을 답할 수 있습니다.
사람이 직접 복구를 승인하기 전까지 로드 밸런서를 점검 모드로 두거나
방화벽에서 앱 연결을 막아 두세요. `serve`는 승인 기록을 보관하지 않습니다.

- `--one-writer`는 번호를 지정하지 않고 현재 열린 서버를 따라갑니다.
  `up --read-only` 표시를 한 번 확인한 `serve`는 실행 중에 그 표시가 사라져도
  한 대만 허용합니다. `--writer`와 `--one-writer` 중 하나만 쓰세요.
- `up`의 기본 설정은 양쪽 쓰기입니다. 이 상태로 `serve`를 옵션 없이 실행하면
  통신이 끊겨도 두 서버 모두 쓰기를 받을 수 있습니다.
  [두 곳에서 같은 데이터를 고치면 어떤 일이 생기는지](../README.ko.md#배포-전-확인-사항) 확인하세요.

### 원인

503의 원인은 본문과 `/state`에 나옵니다.

| 원인 | 의미 |
| --- | --- |
| `read_only` | 일반 계정의 쓰기를 닫아 둔 서버입니다. |
| `two_writers` | 한 대만 열려 있어야 하는데 둘 다 열려 있습니다. 양쪽 모두 503을 답합니다. |
| `peer_unchecked` | 이 노드가 돌아오거나 쓰기를 열었습니다. 그 뒤에 시작한 상대 조회 결과를 기다리세요. |
| `peer_unavailable` | 상대의 마지막 조회가 실패했거나 너무 오래됐습니다. 두 호스트에서 통신과 DB 상태를 점검하세요. |
| `maintenance` | `--writer none`으로 두 경로를 다 막았습니다. |
| `not_selected` | 이 서버의 ID가 운영자가 지정한 번호와 다릅니다. 대기 서버라면 정상입니다. |
| `local_unexpected_writer`, `peer_unexpected_writer` | 허용하지 않은 쪽이 열렸습니다. 앱 연결을 막고 두 서버의 ID와 쓰기 설정을 확인하세요. |
| `local_writer_missing`, `peer_writer_missing` | 허용한 쪽이 읽기 전용입니다. 재시작 여부를 확인하세요. |
| `local_conflict_policy`, `peer_conflict_policy` | 해당 노드에서 복제 충돌 시 중단하는 설정이 빠졌습니다. |
| `local_partly_filled`, `peer_partly_filled` | 해당 노드에서 초기 복사가 끝나지 않았습니다. |
| `writes_blocked` | 열려 있지만 쓰기를 붙잡아 두거나 거절합니다. `FLUSH TABLES WITH READ LOCK`, `innodb_read_only`, `tx_read_only` 때문입니다. |
| `local_unavailable` | 이 노드에 대한 마지막 조회가 실패했습니다. |
| `local_stale` | `--stale-after` 안에 끝난 조회가 없습니다. |
| `node_identity` | 두 서버의 ID가 1과 2로 구분되지 않습니다. 접속 주소와 서버 ID를 확인하세요. |
| `not_configured` | 이 노드에서 `join`이 끝나지 않았습니다. |
| `partly_filled` | 상대에서 데이터를 복사하는 중이거나 [복사가 중간에 끊겼습니다](operations.ko.md#if-filling-an-empty-node-breaks-off). |
| `replication_stopped`, `wrong_source` | 상대를 따라가지 않습니다. |
| `lag_exceeded`, `lag_unknown` | 허용한 지연을 넘었거나 MariaDB가 지연을 알려 주지 않습니다. |
| `history_unknown` | 아직 두 방향의 이력을 모두 대조할 수 없습니다. 두 사본을 보관하고 다음 조회를 확인하세요. |
| `local_history_lost`, `peer_history_lost` | 한쪽이 이미 적용한 변경을 원래 노드가 잃었습니다. [복원 순서](operations.ko.md#restoring-a-node-from-a-backup)를 확인하세요. |

가령 A는 30번까지 갖고 있는데 B는 A의 60번까지 적용했다면, A가 다시 쓰는 31번을
B가 건너뛸 수 있습니다. 두 조회가 동시에 시작되면 첫 응답만으로는 어느 쪽 기록이
앞서는지 알 수 없습니다. `serve`를 시작한 직후나 조회가 끊겼다가 이어진 직후에는
`/health`가 `history_unknown`으로 503을 보낼 수 있습니다. `--writer 1`이나
`--writer 2`를 지정했다면 이때 `/writer`와 `/ready`도 503입니다.

변경을 잃은 A에서는 복제 지연이 0이어도 `/writer`와 `/ready`가 모두 503입니다.
43번 주문을 B가 확인했어도 A에서 조회하면 빠질 수 있기 때문입니다.

다음 조회에서도 A의 기록이 짧으면 A는 `local_history_lost`를 보고합니다.
복원한 노드의 번호가 이미 60을 지났다면 번호만으로 누락을 찾을 수 없습니다.
앱을 다시 연결하기 전에 양쪽의 `check` 결과와 `verify --wait 60`, 주문 장부를 대조하세요.

`/health`의 원인 이름은 [`check`](operations.ko.md)와 같습니다.

### 알아채지 못하는 것

- 가득 찬 디스크, 부족한 권한, 백업 도구가 쓰는 `BACKUP STAGE BLOCK_COMMIT`에 막힌 커밋.
  조회할 때 아무것도 커밋하지 않기 때문입니다.
- `max_connections` 초과는 확실히 알아채지 못합니다. 한도에 이르면 조회도 거절될 수 있어서
  `/writer`가 200과 503 사이를 오갑니다.
- 자기 장비가 절전에 들어갔거나 가상 머신이 일시 정지했던 일. 그동안 단조 시계도 멈출 수
  있어서, 다시 움직이면 옛 응답이 최근 것으로 보입니다. 열려 있던 서버는 상대를 다시 조회할
  때까지 200을 답할 수 있습니다. 시험하지 않았습니다.
- 특별한 권한으로 쓰는 계정. 어떤 계정이 쓸 수 있는지가 아니라 `read_only` 값을 보고
  답합니다.
- 서로 다른 행. `verify`로 확인하세요.
- 방금 끊긴 복제 연결. MariaDB는 연결을 포기할 때까지 지연을 0으로 보고합니다. 기본값으로는
  10초(`--net-timeout`)이고, 그동안 `/ready`도 200입니다.
- `--writer`를 생략하면 두 서버가 모두 읽기 전용이어도 `/health`는 200일 수 있습니다.
  `--writer none`에서는 두 서버를 다 닫아야 정상입니다. 이때도 `/ready`는 200일 수 있습니다.
  조회 전용 계정만 읽기 포트에 연결하세요.

| 옵션 | 기본값 | |
| --- | --- | --- |
| `--listen HOST:PORT` | `127.0.0.1:8306` | |
| `--interval S` | 2 | 노드마다 조회하는 간격(초)입니다. |
| `--stale-after S` | 10 | 이보다 오래된 응답은 없는 것으로 봅니다. `--interval`의 두 배 이상이어야 합니다. |
| `--max-lag-seconds N` | 제한 없음 | `/ready`와 `/health`에 사용합니다. `--writer`를 지정하면 `/writer`에도 적용합니다. |
| `--writer none`, `--writer 1`, `--writer 2` | 지정 안 함 | 양쪽을 다 빼거나 직접 지정한 한 대만 허용합니다. |
| `--one-writer` | 시작 방식에 따름 | 쓰기 서버 번호를 정하지 않고 현재 열린 한 대를 따릅니다. |

조회 한 번에 컨테이너 안에서 `mariadb` 클라이언트 하나가 실행됩니다. HTTP 요청은 마지막
결과만 읽고 새 조회를 시작하지 않습니다. 응답 없이 멈춘 조회는 컨테이너 안에서도 끝냅니다.

## systemd 사용자 유닛으로 실행하기

> 아직 실행해 보지 않았습니다.

`~/.config/systemd/user/mariaduet-serve.service`를 만들고 실제 경로와 주소를 넣습니다.

```ini
[Unit]
Description=mariaduet checks for a load balancer

[Service]
ExecStart=/usr/bin/python3 %h/mariaduet/bin/mariaduet serve --writer none --listen 192.0.2.11:8306
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
```

```sh
systemctl --user daemon-reload
systemctl --user enable --now mariaduet-serve
loginctl enable-linger "$USER"
journalctl --user -u mariaduet-serve     # 응답이 바뀔 때마다 한 줄
```

이 유닛은 DB를 시작하거나 쓰기를 열지 않습니다. 승인한 뒤 양쪽 유닛의 `none`을 같은
번호로 바꾸세요. 유닛을 편집할 때마다 두 호스트에서 `systemctl --user daemon-reload`,
`systemctl --user restart mariaduet-serve` 순으로 실행하고 양쪽의 응답을 대조하세요.

## HAProxy

> 이 설정은 복구 후 별도 승인 없이 연결을 다시 받을 수 있습니다.
> 승인이 필요하면 [목적지 하나만 지정하는 설정](#두-서버가-돌아와도-쓰기를-닫아-둘-때)을 사용하세요.

**처음 켰을 때는 두 서버 모두 연결 대상에서 뺍니다.** B의 첫 응답이 늦어지는
동안 A가 503을 답하면 B에 연결이 갈 수 있습니다. 그래서 쓰기와 읽기 양쪽에
[`init-state fully-down`](https://docs.haproxy.org/3.2/configuration.html#5.2-init-state)을 넣었습니다.
HAProxy 3.2.31에서 확인했습니다. 2.8.35는 이 옵션을 거부합니다. 검사에 실패하면
옵션을 지우고 재시작하지 마세요. 기존 설정과 앱 차단을 유지한 채 버전부터 확인하세요.

아래의 IP 두 개를 실제 사설 주소로 바꾸고 `haproxy -c -f haproxy.cfg`로 검사합니다.
양쪽 `serve`에는 같은 `--writer` 값을 씁니다. 앱의 쓰기 계정은 3307에만 연결하고
3308에는 조회 권한만 있는 계정을 사용하세요. **3308을 통해서도 쓰기 SQL을 보낼 수 있습니다.**

```text
global
    maxconn 4096

defaults
    mode tcp
    timeout connect 3s
    timeout check 3s
    timeout client 1h
    timeout server 1h

frontend mariadb_write
    bind 127.0.0.1:3307
    # Reject new clients if HAProxy considers both writers available.
    tcp-request connection reject if { nbsrv(mariadb_writer) gt 1 }
    default_backend mariadb_writer

backend mariadb_writer
    option httpchk GET /writer
    http-check expect status 200
    default-server init-state fully-down check port 8306 inter 2s downinter 1s fall 2 rise 1 on-marked-down shutdown-sessions
    server mariadb1 192.0.2.11:3306
    server mariadb2 192.0.2.12:3306

# The closed server lags. Use this port only for reads that may be old.
frontend mariadb_read
    bind 127.0.0.1:3308
    default_backend mariadb_ready

backend mariadb_ready
    option httpchk GET /ready
    http-check expect status 200
    default-server init-state fully-down check port 8306 inter 2s downinter 1s fall 2 rise 1 on-marked-down shutdown-sessions
    server mariadb1 192.0.2.11:3306
    server mariadb2 192.0.2.12:3306
```

`python3 test/check_haproxy.py`로 위 설정을 로컬 소켓 두 개에
연결해 볼 수 있습니다. HAProxy 3.2가 필요합니다. DB를 띄우지 않고 B의 첫
응답을 늦춥니다. 마지막 다섯 줄의 `writer`가 `none → A → none → B → none`
순서여야 합니다. 마지막은 두 곳에서 모두 200을 답해 새 연결을 거절한 경우입니다.

- HAProxy가 두 서버를 모두 사용 가능하다고 판단할 때 `tcp-request connection reject`가
  새 연결을 막습니다. 이미 열린 세션은 그대로 남습니다.
- 닫아 둔 서버는 뒤처집니다. 3308 포트는 오래된 값을 읽어도 되는 조회에만 쓰세요.
- 애플리케이션이 있는 장비나, 애플리케이션만 닿을 수 있는 주소에서 받으세요.
- MariaDB에는 로드 밸런서의 주소가 클라이언트 주소로 보입니다. 앱 계정의 호스트를 그 주소에
  맞추세요.
- `on-marked-down shutdown-sessions`는 이전 쓰기 서버로 열린 세션을 끊습니다. 커밋 중이던
  클라이언트는 결과를 알 수 없는 것으로 보고 확인해야 합니다.
- 이 예시는 두 번 연속 실패한 뒤에야 서버를 제외합니다(`fall 2`). 첫 503 뒤에도
  그 서버로 연결될 수 있습니다. 상대가 응답하지 않는 동안에는 `serve`를 재시작해도
  쓰기 서버로 내보내지 않습니다. 연결을 막고 두 노드의 상태를 따로 확인하세요.
- 이 설정에서는 서버를 `backup`으로 지정하지 마세요. 둘 다 열려 있어도 HAProxy가 한 대로
  세기 때문에 `reject` 줄이 동작하지 않습니다.
- 쓰기 서버가 멈췄고 아직 다른 서버를 열지 않았다면 읽기 포트에도 연결할 서버가 없습니다.
  닫아 둔 서버가 더는 변경을 받지 못하기 때문입니다.

양쪽에 쓰는 구성에서는 `reject` 줄을 빼세요. 평소에 모든 클라이언트가 같은 노드를 쓰게
하려면 한 대를 `backup`으로 지정합니다. 돌아온 노드는 밀린 변경을 다 적용하기 전에도
`/writer`에 200을 답합니다. 그 노드로 돌아간 클라이언트가 오래된 행을 읽고 새 값을 덮어쓸
수 있습니다. 이것이 문제가 되면 쓰기 서버를 한 대만 여세요.

## keepalived

> 아래 keepalived 설정은 실행해 보지 않았습니다.

keepalived는 주소 하나를 두 서버 사이에서 옮깁니다. 쓰기 서버가 한 대인 구성에서 사용하세요.
양쪽에 같은 파일을 두고, 두 번째 서버에서는 `unicast_src_ip`와 `unicast_peer`의 주소를
맞바꿉니다.

```text
global_defs {
    script_user nobody
    enable_script_security
}

vrrp_script mariadb_writer {
    script "/usr/bin/curl -fsS -o /dev/null -m 2 http://127.0.0.1:8306/writer"
    interval 2
    timeout 3
    fall 2
    rise 1
}

vrrp_instance mariadb {
    state BACKUP
    nopreempt
    interface eth0
    virtual_router_id 63
    priority 100
    advert_int 1
    unicast_src_ip 192.0.2.11
    unicast_peer {
        192.0.2.12
    }
    virtual_ipaddress {
        192.0.2.10/24
    }
    track_script {
        mariadb_writer
    }
}
```

- 스크립트에 `weight`가 없으므로 검사에 실패한 서버는 주소를 내려놓습니다. 양쪽 모두
  `nopreempt`를 켠 `BACKUP`으로 시작하므로, 돌아온 서버가 주소를 다시 가져가지 않습니다.
- keepalived는 세션을 끊지 않습니다. 주소가 옮겨 가면 그 주소로 연결했던 클라이언트는 자기
  제한 시간까지 기다립니다. 클라이언트에 시간 제한과 TCP keepalive를 설정하거나, 이 주소 뒤에
  HAProxy를 두세요.
- 두 서버가 동시에 주소를 가질 수 있습니다. 격리 여부를 이 주소로 판단하지 마세요.
- 이 주소를 `--peer`에 쓰지 마세요. 노드가 자기 자신에게 접속하게 됩니다.
- `--publish 192.0.2.11:3306:3306`으로 연 포트는 192.0.2.10으로는 응답하지 않습니다. HAProxy가 그
  주소에서 받게 하거나, 그 주소까지 포함해 게시하고 방화벽에서 포트를 제한하세요.

## 시험한 범위

같은 장비에서 Docker로 MariaDB 11.8.10을 두 대 띄웠습니다.
[재현 스크립트](../test/scenarios.sh)는 서버마다 `serve`를 하나씩 실행하고
`/writer`를 반복해서 읽습니다. [이번 실행 기록](../test/results/routing-approved-arm64-docker.log)에서 센 횟수입니다.

| 시험 | 그때 보낸 요청 | 확인한 결과 |
| --- | --- | --- |
| t15 | 통신 단절을 감지한 뒤 20초 동안 양쪽 조회 | 348번 모두 양쪽 503. A의 DB는 여전히 쓰기 가능 |
| t16 | 양쪽이 열린 상태에서 `--one-writer`로 조회 | 35번 모두 양쪽 503, 사유는 `two_writers` |
| t17 | B의 응답이 없는 동안 A의 `serve`를 재시작하고 12초간 조회 | A에서 209번 모두 503 |
| t18 | A만 허용한 채 A를 닫고 B를 열어 조회 | 70번 모두 양쪽 503. B를 지정하고 검사한 뒤에만 B가 200 |

t18에서 앱은 A에 주문 1번, B에 주문 2번을 썼습니다. 마지막에 두 서버 모두
1번과 2번이 한 건씩 있었습니다. 별도 시험에서는 두 경로가 503인 동안에도
열려 있는 DB에 직접 연결하면 쓸 수 있었습니다. 이 시험의 쓰기는 롤백했습니다.

조회 사이에 있었던 일이나 장애를 감지하기까지 걸리는 시간은 이 횟수로 알 수 없습니다.
[예전 실행 기록](../test/results/routing-arm64-docker.log)은 상대의 응답을 필수로
바꾸기 전 결과입니다. 위 시험은 `serve`의 응답을 직접 읽었습니다.

### A를 멈추면 언제부터 503이 오나요?

Ubuntu 24.04 한 대에서 rootless Podman 4.9.3으로 MariaDB 11.8.10 두 대를
띄웠습니다. `t17`에서 A에 `SIGSTOP`을 보낸 **뒤** A의 `/writer`를 조회하기
시작했습니다. 요청 사이에 50ms를 쉬었습니다. 첫 503까지 세 번의 측정값입니다.

```text
writer frozen 3 times: 503 after 3870 3464 3921 ms
```

이 시간에는 이미 맺은 앱 연결이 끊길 때까지의 대기가 들어 있지 않습니다.
아래는 다른 장비와 장애 조건에서 잰 값입니다. 두 숫자를 더해 복구 시한을
정하거나, 그만큼 기다린 뒤 B에서 쓰기를 열면 안 됩니다.

### 연결이 끊기는 데 걸린 시간

별도 시험으로 HAProxy 3.2.31을 두 DB 앞에 놓았습니다. IP와 포트를 루프백의 임시
포트로 바꿨습니다. A가 `peer_unavailable`을 보고한 뒤 이미 연결된 앱 세션이
끊기는 데 이번에는 **3.1초**가 걸렸습니다. 장애 발생부터 잰 시간이나 상한선은 아닙니다.
다음 12번의 새 연결도 모두 실패했습니다.

통신을 복구하기 전에 두 `serve`를 `--writer none`으로 바꿨습니다. 회선을 다시
연결하고 여섯 번 접속했지만 한 번도 쓰기 서버에 닿지 않았습니다. A가 지정된 상태에서
B만 열었을 때도 20번 모두 실패했습니다. B를 확인하고 2번을 지정하자 주문 2번이
B에 들어갔습니다. 양쪽에 1번과 2번이 한 건씩 남았습니다.
[앱 접속 시험 기록](../test/results/haproxy-3.2-arm64-docker.log)
