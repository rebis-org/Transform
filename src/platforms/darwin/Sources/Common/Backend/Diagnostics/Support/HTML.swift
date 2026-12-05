import Foundation
import Markup

public enum SupportReportDocument {
    public static func render(_ snapshot: SupportReportSnapshot) -> String {
        let generated = snapshot.generatedAt.formatted(date: .long, time: .standard)
        return MarkupNode.element("html", ["lang": "en"], [
            .element("head", [:], [
                .element("meta", ["charset": "utf-8"]),
                .element("meta", ["name": "viewport", "content": "device-width, initial-scale=1"]),
                .element("title", [:], [.text("Transform Diagnostics Report")]),
                .element("style", [:], [.raw(css)]),
            ]),
            .element("body", [:], [
                .element("h1", [:], [.text("Transform Diagnostics Report")]),
                .element("p", ["class": "meta"], [.text("Generated \(generated)")]),
            ] + snapshot.chapters.map(section)),
        ]).html
    }

    private static func section(_ chapter: SupportReportSnapshot.Chapter) -> MarkupNode {
        .element("section", [:], [
            .element("h2", [:], [.text(chapter.title)]),
            .element("dl", [:], chapter.rows.flatMap { row in
                [
                    .element("dt", [:], [.text(row.key)]),
                    .element("dd", [:], [.element("pre", [:], [.text(row.value)])]),
                ]
            }),
        ])
    }

    private static let css = """
    :root {
      --ink: light-dark(#000000, #ffffff);
      --muted: #808080;
      --background: light-dark(#ffffff, #000000);
    }
    html {
      color-scheme: light dark;
    }
    body {
      margin: 0 auto;
      max-width: 42rem;
      padding: 4rem 1.5rem;
      background: var(--background);
      color: var(--ink);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Noto Sans", "Noto Sans SC", sans-serif;
      font-size: 1rem;
      line-height: 1.625;
      -webkit-font-smoothing: antialiased;
      -moz-osx-font-smoothing: grayscale;
    }
    h1 {
      font-size: 1.5rem;
      font-weight: 600;
      letter-spacing: -0.01em;
      margin: 0 0 3rem;
    }
    h2 {
      font-size: 0.75rem;
      font-weight: 600;
      text-transform: uppercase;
      letter-spacing: 0.06em;
      color: var(--muted);
      margin: 0 0 1rem;
    }
    section {
      margin: 0 0 3rem;
    }
    dl {
      display: grid;
      grid-template-columns: 11rem 1fr;
      gap: 0.5rem 1rem;
      margin: 0;
      font-size: 0.875rem;
    }
    dt {
      color: var(--muted);
    }
    dd {
      margin: 0;
    }
    pre {
      margin: 0;
      white-space: pre-wrap;
      word-break: break-word;
      font: inherit;
    }
    .meta {
      color: var(--muted);
      margin: -2rem 0 3rem;
    }
    """
}
