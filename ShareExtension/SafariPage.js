// Safari passes the completion payload to the share extension as a property list.
var ExtensionPreprocessingJS = {
    run: function (context) {
        const selectedText = window.getSelection ? window.getSelection().toString() : "";
        const result = { title: document.title || "", url: window.location.href, selectedText };
        if (!selectedText.trim() && /^https?:$/.test(window.location.protocol)) {
            try {
                const article = ExtensionPreprocessingJS.article(document);
                if (article) result.articleJSON = JSON.stringify(article);
            } catch (_) {
                // An oversized or unreadable page can still be shared as a link.
            }
        }
        context.completionFunction(result);
    },

    article: function (doc) {
        const omit = "nav,aside,footer,form,button,script,style,link,template,noscript,iframe,svg,canvas,video,audio,[hidden],[inert],[aria-hidden='true'],[role='navigation'],[role='banner'],[role='contentinfo'],[role='dialog'],[data-ad-slot],[data-ad-client]";
        const noise = /(?:^|[\s_-])(?:ad|ads|advert|advertisement|advertising|adslot|sponsored|sidebar|related|newsletter|subscribe|share-buttons|social-share|cookie-banner|comments)(?:$|[\s_-])/i;
        const block = "address,article,aside,blockquote,dd,div,dl,dt,figcaption,figure,h1,h2,h3,h4,h5,h6,header,hr,li,main,ol,p,pre,section,table,tr,ul";
        const clean = text => (text || "").replace(/\s+/g, " ").trim();
        const escape = text => text.replace(/[\\`*_\[\]<>~]/g, "\\$&");
        function address(raw) {
            if (!raw || raw.length > 8192) return "";
            try {
                const url = new URL(raw, doc.baseURI);
                return /^https?:$/.test(url.protocol) ? url.href : "";
            } catch (_) { return ""; }
        }
        function ignored(element) {
            if (element.matches(omit) || noise.test(element.id + " " + element.getAttribute("class"))) return true;
            const style = doc.defaultView.getComputedStyle(element);
            return style.display === "none" || style.visibility === "hidden" || style.contentVisibility === "hidden";
        }

        // Choose the article with the most prose, including on pages with teaser cards.
        function strongest(selector) {
            let winner = null, best = -1;
            const candidates = doc.querySelectorAll(selector);
            for (let i = 0; i < Math.min(candidates.length, 48); i++) {
                const candidate = candidates[i];
                if (candidate.closest(omit) || ignored(candidate)) continue;
                const paragraphs = candidate.querySelectorAll("p");
                let score = 0;
                for (let j = 0; j < Math.min(paragraphs.length, 80); j++) {
                    score += Math.min(1000, paragraphs[j].textContent.length);
                }
                if (score > best) { best = score; winner = candidate; }
            }
            return winner;
        }
        const root = strongest("[itemprop~='articleBody'],.entry-content,.article-body,.post-content") ||
                     strongest("article") || strongest("main,[role='main']") || doc.body;
        if (!root) return null;
        const heading = root.querySelector("h1") || root.closest("article")?.querySelector("h1");
        const title = clean(heading?.textContent || doc.querySelector("meta[property='og:title']")?.content || doc.title).slice(0, 1024);

        const blocks = [];
        let buffer = "", characters = 0, nodes = 0;
        function emit(value) {
            characters += (value.text || "").length + (value.url || "").length + (value.caption || "").length + (value.alt || "").length;
            if (characters > 300000 || blocks.length >= 4000) throw new RangeError("Article too long");
            blocks.push(value);
        }
        function flush(format) {
            let text = buffer.trim();
            buffer = "";
            if (!text) return;
            if (format.item) {
                text = format.item.prefix + text;
                format.item.prefix = " ".repeat(format.item.indent);
            } else if (format.heading) {
                text = "#".repeat(format.heading) + " " + text;
            } else {
                text = text.replace(/^([#>+*-])(?=\s)|^(\d+)([.)])(?=\s)/gm,
                    (match, marker, number, end) => marker ? "\\" + marker : number + "\\" + end);
            }
            if (format.quote) text = text.split("\n").map(line => "> ".repeat(format.quote) + line).join("\n");
            emit({kind: "markdown", text});
        }
        function sourceSet(raw) {
            if (!raw || raw.length > 32768) return "";
            let best = "", score = -1;
            for (const part of raw.split(",")) {
                const [path, descriptor] = part.trim().split(/\s+/);
                const url = address(path);
                const value = descriptor ? parseFloat(descriptor) : 1;
                if (url && value > score) { best = url; score = value; }
            }
            return best;
        }
        function image(element) {
            const width = Number(element.getAttribute("width")), height = Number(element.getAttribute("height"));
            if ((width > 0 && width <= 2) || (height > 0 && height <= 2)) return;
            const picture = element.closest("picture");
            let alternative = "";
            if (picture) {
                for (const source of picture.querySelectorAll("source[srcset]")) {
                    if (source.media && !doc.defaultView.matchMedia(source.media).matches) continue;
                    alternative = sourceSet(source.srcset);
                    if (alternative) break;
                }
            }
            const lazy = sourceSet(element.getAttribute("data-srcset")) || address(element.getAttribute("data-src"));
            const url = (element.naturalWidth > 2 ? address(element.currentSrc) : "") || lazy ||
                        alternative || sourceSet(element.getAttribute("srcset")) || address(element.currentSrc) || address(element.getAttribute("src"));
            if (!url || (element.complete && element.naturalWidth > 0 && element.naturalWidth <= 2 && !lazy)) return;
            const figure = element.closest("figure");
            const caption = figure?.querySelector("figcaption");
            emit({kind: "image", url, alt: clean(element.alt).slice(0, 2048),
                  caption: clean(caption?.textContent).slice(0, 4096)});
        }
        function fence(text, minimum) {
            const lengths = Array.from(text.matchAll(/`+/g), match => match[0].length + 1);
            return "`".repeat(lengths.reduce((width, n) => Math.max(width, n), minimum));
        }
        function visit(node, format, depth) {
            if (++nodes > 50000 || depth > 200) throw new RangeError("Article too complex");
            if (node.nodeType === 3) {
                if (node.length + buffer.length > 300000) throw new RangeError("Article too long");
                buffer += escape(node.data.replace(/\s+/g, " "));
                return;
            }
            if (node.nodeType !== 1 || ignored(node)) return;
            const tag = node.localName;
            if (node === heading || (tag === "figcaption" && node.closest("figure")?.querySelector("img"))) return;
            if (tag === "br") { buffer += "  \n"; return; }
            if (tag === "img") { flush(format); image(node); return; }
            if (tag === "pre") {
                flush(format);
                const text = node.textContent;
                if (text.length > 300000) throw new RangeError("Article too long");
                if (text.trim()) {
                    const ticks = fence(text, 3);
                    emit({kind: "markdown", text: ticks + "\n" + text.replace(/\n$/, "") + "\n" + ticks});
                }
                return;
            }
            if (tag === "code") {
                const text = node.textContent;
                if (text.length > 300000) throw new RangeError("Article too long");
                if (text.trim()) {
                    const ticks = fence(text, 1);
                    const padding = text.startsWith("`") || text.endsWith("`") ? " " : "";
                    buffer += ticks + padding + text + padding + ticks;
                }
                return;
            }
            const boundary = node.matches(block);
            if (boundary) flush(format);
            let inner = format;
            if (/^h[1-6]$/.test(tag)) inner = {...format, heading: Number(tag[1])};
            if (tag === "blockquote") inner = {...format, quote: (format.quote || 0) + 1};
            if (tag === "ol" || tag === "ul") {
                const step = node.reversed ? -1 : 1;
                const first = node.hasAttribute("start") ? node.start : (node.reversed ? node.children.length : 1);
                inner = {...format, list: {ordered: tag === "ol", next: first, step, depth: (format.list?.depth || 0) + 1}};
            }
            if (tag === "li") {
                const list = format.list;
                if (list && node.hasAttribute("value")) list.next = node.value;
                const marker = list?.ordered ? String(list.next) + ". " : "- ";
                if (list) list.next += list.step;
                const prefix = "    ".repeat(Math.max(0, (list?.depth || 1) - 1)) + marker;
                inner = {...format, item: {prefix, indent: prefix.length}};
            }
            const start = buffer.length;
            for (const child of node.childNodes) visit(child, inner, depth + 1);
            if (boundary) { flush(inner); return; }

            // Wrap only inline text. A linked image is already its own block.
            if (!["a", "strong", "b", "em", "i", "del", "s"].includes(tag) || node.querySelector("img," + block)) return;
            const inside = buffer.slice(start);
            const value = inside.trim();
            if (!value) return;
            const link = tag === "a" ? address(node.getAttribute("href")) : "";
            const mark = ["strong", "b"].includes(tag) ? "**" : ["em", "i"].includes(tag) ? "*" : ["del", "s"].includes(tag) ? "~~" : "";
            const wrapped = link ? "[" + value + "](<" + link + ">)" : mark + value + mark;
            buffer = buffer.slice(0, start) + inside.replace(value, () => wrapped);
        }
        visit(root, {}, 0);
        flush({});
        if (!blocks.some(block => block.kind === "markdown")) return null;
        return {title, sourceURL: doc.location.href, blocks};
    }
};
