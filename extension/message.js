// Opens from the toolbar button on pages where a message can't be shown in the page.
document.getElementById('message').textContent = decodeURIComponent(location.hash.slice(1));
