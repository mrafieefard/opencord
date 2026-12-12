// Google Maps in a frame, moved by the search box. The `output=embed`
// address needs no API key.
const frame = document.getElementById("map");
const input = document.getElementById("place");
const FIRST_PLACE = "Tehran";

function show(place) {
  frame.src = "https://www.google.com/maps?output=embed&q=" + encodeURIComponent(place);
}

document.getElementById("search").addEventListener("submit", (event) => {
  event.preventDefault();
  const place = input.value.trim();
  if (!place) return;
  localStorage.setItem("place", place);
  show(place);
});

input.value = localStorage.getItem("place") || "";
show(input.value || FIRST_PLACE);
