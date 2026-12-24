// The first page of a file as MuPDF's drawing list: mutool run tools/benchlist.js FILE
new Document(scriptArgs[0]).loadPage(0).toDisplayList();
