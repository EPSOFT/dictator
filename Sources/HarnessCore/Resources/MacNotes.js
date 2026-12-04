function noteLine(line) {
    return line.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;").replace(/^ | (?= )/g, "&nbsp;");
}

function noteParagraphs(value) {
    return String(value).split(/\r\n?|\n/).map(line => "<div>" + (line.length ? noteLine(line) : "<br>") + "</div>").join("");
}

function appendedBody(body, text) {
    const added = noteParagraphs(text);
    const end = body.lastIndexOf("</body>");
    return end < 0 ? body + added : body.slice(0, end) + added + body.slice(end);
}

function availableNote(note) {
    try {
        return note.exists() && note.passwordProtected() === false;
    } catch (error) {
        return false;
    }
}

function dispatch(action, args) {
    return handleNotes(Application("com.apple.Notes"), action, args);
}

function handleNotes(app, action, args) {
    if (action === "folders" || action === "search") {
        const searching = action === "search";
        const collection = searching ? app.notes : app.folders;
        let index = Number(args[0]);
        const count = collection.length;
        if (!Number.isSafeInteger(index) || index < 0 || index > count) return JSON.stringify({error: "page"});
        const query = searching ? args[1].toLocaleLowerCase() : "";
        const end = Math.min(index + 100, count);
        const deadline = Date.now() + 12000;
        const result = {items: [], unavailable: 0};
        while (index < end && result.items.length < 25 && Date.now() < deadline) {
            const item = collection[index++];
            if (searching && !availableNote(item)) {
                result.unavailable++;
                continue;
            }
            try {
                const title = item.name();
                if (searching && !title.toLocaleLowerCase().includes(query) && !item.plaintext().toLocaleLowerCase().includes(query)) continue;
                const id = item.id();
                if (id.length > 1024) continue;
                result.items.push({id: id, name: title.slice(0, 256)});
            } catch (error) {
                result.unavailable++;
            }
        }
        if (index < count) result.nextPageToken = String(index);
        return JSON.stringify(result);
    }
    if (action === "folder" || action === "create") {
        const folder = args[0] === "default" ? app.defaultAccount.defaultFolder : app.folders.byId(args[0]);
        if (!folder.exists()) return JSON.stringify({error: "unavailable"});
        if (action === "folder") return JSON.stringify({id: folder.id(), name: folder.name().slice(0, 256)});
        const body = noteParagraphs(args[1]) + (args[2] === "" ? "" : noteParagraphs(args[2]));
        const note = app.make({new: "note", at: folder, withProperties: {body: body}});
        try {
            return JSON.stringify({id: note.id()});
        } catch (error) {
            return JSON.stringify({created: true});
        }
    }
    const note = app.notes.byId(args[0]);
    if (!availableNote(note)) return JSON.stringify({error: "unavailable"});
    const title = note.name().slice(0, 256);
    const modified = String(note.modificationDate().getTime());
    if (action === "inspect") return JSON.stringify({id: args[0], name: title, revision: modified, attachments: note.attachments.length});
    if (action === "read") {
        const text = note.plaintext();
        return JSON.stringify({id: args[0], name: title, text: text.slice(0, 16384), truncated: text.length > 16384});
    }
    if (action === "append") {
        if (modified !== args[1]) return JSON.stringify({error: "changed"});
        if (note.attachments.length !== 0) return JSON.stringify({error: "attachments"});
        note.body = appendedBody(String(note.body()), args[2]);
        return JSON.stringify({id: args[0], appended: true});
    }
    return JSON.stringify({error: "unavailable"});
}
