# StreamingText

The app and simulator use the pacing, character buffer and observable driver from
[Halil Özel's StreamingText](https://github.com/halilozel1903/StreamingText/tree/4306927c3d01a8764bb5062e83a04e08fe5a6c05/Sources/StreamingText)
at revision 4306927c3d01a8764bb5062e83a04e08fe5a6c05.
The full Swift package declares iOS 17. These three files are included locally
to keep iOS 16 support, with an iOS 17 availability annotation on the driver.
The Markdown renderer is Microsoft's SwiftStreamingMarkdown.

The [MIT license](XiaoBaiPocket/StreamingText/StreamingText-LICENSE.txt)
is also bundled with the app.
