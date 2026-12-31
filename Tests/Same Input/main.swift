// The equal input of rule-codes-forks F18: `rule codes fork input` builds this program over apple/swift-nio
// and over this fork, and compares what comes out of both.

Same(
    make: { random in Case(&random) },
    show: { input in input.text },
    causes: Case.causes,
    operations: [
        ("read a request", { input in try input.request.read() }),
        ("read a response", { input in try input.response.read() }),
        ("write a request", { input in try input.written.request() }),
        ("write a response", { input in try input.written.response() }),
        ("write a checked request", { input in try input.written.request(isChecked: true) }),
        ("write a checked response", { input in try input.written.response(isChecked: true) }),
        ("read frames", { input in try input.frames.read() }),
        ("write frames", { input in try input.frames.write() }),
        ("accept a socket key", { input in try input.frames.accept() }),
        ("read a client hello", { input in try input.hello.read() }),
        ("talk over sockets", { input in try input.sockets.talk() }),
        ("use files", { input in try input.files.use() }),
    ]
).run()
