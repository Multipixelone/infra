# Today v1 consumer tests

From the infra repository root, use Python 3.12+ with IANA timezone data and
Unix sockets. The independent suite uses the standard library only:

```sh
PYTHONPATH=pkgs/today python3 -B -m unittest discover -s pkgs/today/tests -v
```

`fixtures/` contains byte-for-byte copies of
`contracts/commutecompass/v1/fixtures/` from Commonplace
`6594aba615f0a2ec491e3647568fdf10e9ac4016`. Use its clocks and original response
bytes; keep supplemental data synthetic and separate. The manifest covers
validation, freshness, effective alarm states, and compact output. The CLI
suite checks local detail and wire bytes, including branch expiry and redacted
cache errors. The independent socket and cache tests cover HTTP and publication
failures, unsafe files, writer contention, and readers spanning a publish.

The opt-in Pass 1 test uses the candidate source in `../commutecop`, Linux
with procfs, and the producer's test dependency `jsonschema[format]`. Run it
separately so a missing producer or dependency fails the requested joint run
without affecting the independent suite:

```sh
PYTHONPATH=pkgs/today:../commutecop/src python3 -B pkgs/today/tests/joint_today.py -v
```

The joint test uses the runtime schema `today/today.schema.json`
(relative to `pkgs/today`) and feeds typed synthetic inputs to the real
producer, not a canned JSON reply. It exercises the real refresh and compact
commands with an injected read clock and temporary Unix socket and cache.
Neither suite needs live services, credentials, alarm configuration, or a
deployed pin. These are script/application tests, not Nix packaging, service
activation, or terminal adapter validation.
