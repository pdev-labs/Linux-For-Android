const params = new URLSearchParams(window.location.search);
if (params.get("error")) {
  const box = document.getElementById("err");
  if (box) box.hidden = false;
}
