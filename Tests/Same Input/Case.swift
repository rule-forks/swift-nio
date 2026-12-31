// One input holds a part for each engine that the fork replaces; every operation reads its own part.

struct Case {
    var request: Message
    var response: Message
    var written: Written
    var frames: Frames
    var hello: Hello
    var sockets: Sockets
    var files: Files

    init(_ random: inout Random) {
        request = Message(request: &random)
        response = Message(response: &random)
        written = Written(&random)
        frames = Frames(&random)
        hello = Hello(&random)
        sockets = Sockets(&random)
        files = Files(&random)
    }

    var text: String {
        "request \(request.text); response \(response.text); written \(written.text); frames \(frames.text); "
            + "hello \(hello.bytes); sockets \(sockets.text); files \(files.steps)"
    }
}
