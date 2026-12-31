// The compositor's tests: the trial's headless driver turned into a test
// harness. Each test makes its own oc::Compositor, starts clients on private
// connections (the GTK/WebKitGTK test client, or the hostile client) and
// plays input as the plugin will.
//
// usage: oc_compositor_test [--list] [TEST...]   (all tests by default)
// Run by tests/compositor/run.sh inside `dbus-run-session`, with no
// WAYLAND_DISPLAY or DISPLAY: the clients reach only this compositor.
#include <cmath>

#include "harness.h"

namespace octest {
namespace {
// ---------------------------------------------------------------------------

bool a_toplevel_gets_its_size_and_delivers_frames() {
  // Mutation: the toplevel configure ignores set_size (sends 0×0), so GTK
  // draws its default 640×480 and the 400×300 check fails.
  Harness h;
  CHECK(h.c, "no compositor");
  h.c->set_size(7, 400, 300, 1);
  h.expected_size[7] = {400, 300};
  Proc* p = h.SpawnPages({{"7", ""}});
  CHECK(p, "no client");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 5; }, kStartMs),
        "area 7 got %d frames", h.frames[7]);
  CHECK(h.Toplevels(7) == 1, "area 7 has %d toplevels", h.Toplevels(7));
  CHECK(h.last_size[7] == std::make_pair(400, 300), "frames are %dx%d",
        h.last_size[7].first, h.last_size[7].second);
  CHECK(h.wrong_size[7] == 0, "%d frames of area 7 weren't 400x300",
        h.wrong_size[7]);
  CHECK(Loaded(h, p, "7"), "the page didn't load");
  CHECK(Harness::Saw(p, {"PAGE 7", "\"w\":400", "\"h\":300"}),
        "the page doesn't see 400x300");
  return true;
}

bool two_toplevels_of_one_client_are_told_apart_by_area() {
  // Mutation: pointer events go to the first mapped toplevel whatever the
  // area, so the click in area 9 lands in area 7's page.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  h.c->set_size(9, 320, 200, 1);
  h.expected_size[7] = {400, 300};
  h.expected_size[9] = {320, 200};
  Proc* p = h.SpawnPages({{"7", ""}, {"9", ""}});
  CHECK(p, "no client");
  CHECK(
      h.WaitFor([&] { return h.frames[7] >= 3 && h.frames[9] >= 3; }, kStartMs),
      "frames: area 7 %d, area 9 %d", h.frames[7], h.frames[9]);
  CHECK(h.Toplevels(7) == 1 && h.Toplevels(9) == 1, "toplevels: %d and %d",
        h.Toplevels(7), h.Toplevels(9));
  CHECK(h.wrong_size[7] == 0 && h.wrong_size[9] == 0,
        "wrong sizes: area 7 %d, area 9 %d", h.wrong_size[7], h.wrong_size[9]);
  CHECK(Loaded(h, p, "7") && Loaded(h, p, "9"), "pages didn't load");
  h.Click(9, 31, 171);
  CHECK(h.WaitFor(
            [&] {
              return Harness::Saw(
                  p, {"PAGE 9", "pointerdown", "\"x\":31", "\"y\":171"});
            },
            kEventMs),
        "the click in area 9 didn't reach area 9's page");
  CHECK(!Harness::Saw(p, {"PAGE 7", "pointerdown"}),
        "the click in area 9 reached area 7's page");
  return true;
}

bool a_toplevel_without_an_area_is_closed_and_never_reported() {
  // Mutation: a toplevel with no area is accepted (bound to area 0 and
  // reported), so a second view is added and nothing is closed.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  Proc* a = h.SpawnPages({{"none", ""}, {"7", ""}});
  CHECK(a, "no client");
  CHECK(h.WaitFor([&] { return Harness::Saw(a, {"CLIENT closed none"}); },
                  kStartMs),
        "the toplevel without an area wasn't closed");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 3; }, kStartMs),
        "area 7 got %d frames", h.frames[7]);
  // A second toplevel for an area that has one: closed too.
  Proc* b = h.SpawnPages({{"7", ""}});
  CHECK(b, "no second client");
  CHECK(
      h.WaitFor([&] { return Harness::Saw(b, {"CLIENT closed 7"}); }, kStartMs),
      "the second toplevel for area 7 wasn't closed");
  int before = h.frames[7];
  h.Pump(1000);
  CHECK(h.frames[7] > before, "area 7 stopped drawing");
  CHECK(h.added_order.size() == 1, "%zu views were reported, not 1",
        h.added_order.size());
  CHECK(h.views[h.added_order[0]].area == 7, "the view is in area %lld",
        (long long)h.views[h.added_order[0]].area);
  CHECK(!Harness::Saw(a, {"CLIENT closed 7"}), "area 7's page was closed");
  return true;
}

bool a_select_popup_stays_inside_the_area() {
  // Mutation: PlacePopup ignores the area (no flip, slide or clamp), so the
  // select near the bottom right opens below it, outside the area.
  Harness h;
  const int W = 400, H = 300;
  // The select (100×24) at each corner of a 400×300 area.
  const std::vector<std::pair<int, std::pair<int, int>>> cases = {
      {21, {10, 10}}, {22, {290, 10}}, {23, {10, 270}}, {24, {290, 270}}};
  std::vector<std::pair<std::string, std::string>> pages;
  for (auto& [area, pos] : cases) {
    h.c->set_size(area, W, H, 1);
    pages.push_back({std::to_string(area), "#sel=" + std::to_string(pos.first) +
                                               "," +
                                               std::to_string(pos.second)});
  }
  Proc* p = h.SpawnPages(pages);
  CHECK(p, "no client");
  for (auto& [area, pos] : cases) {
    CHECK(Loaded(h, p, std::to_string(area).c_str()), "area %d didn't load",
          area);
    CHECK(h.WaitFor([&, a = area] { return h.frames[a] >= 2; }, kStartMs),
          "area %d isn't drawing", area);
    h.Click(area, pos.first + 50, pos.second + 12);
    CHECK(h.WaitFor(
              [&, a = area] {
                uint32_t v = h.Popup(a);
                return v && h.views[v].placed;
              },
              kEventMs),
          "the select in area %d opened no popup", area);
    const View& v = h.views[h.Popup(area)];
    printf("TEST area %d: select at %d,%d, popup geometry %d,%d %dx%d\n", area,
           pos.first, pos.second, v.geometry.x, v.geometry.y, v.geometry.width,
           v.geometry.height);
    CHECK(Inside(v.geometry, W, H),
          "area %d: popup %d,%d %dx%d leaves [0,%d]x[0,%d]", area, v.geometry.x,
          v.geometry.y, v.geometry.width, v.geometry.height, W, H);
    uint32_t popup = h.Popup(area);
    h.c->dismiss_popups(area);
    CHECK(h.WaitFor([&] { return h.views[popup].removed; }, kEventMs),
          "area %d: the popup stayed after dismiss", area);
  }
  // The same select again: GTK makes the popup again, and it is placed and
  // dismissed like the first.
  h.Click(21, 60, 22);
  CHECK(h.WaitFor(
            [&] {
              uint32_t v = h.Popup(21);
              return v && h.views[v].placed;
            },
            kEventMs),
        "the select in area 21 didn't open a second time");
  uint32_t again = h.Popup(21);
  CHECK(Inside(h.views[again].geometry, W, H),
        "the second popup leaves the area");
  h.c->dismiss_popups(21);
  CHECK(h.WaitFor([&] { return h.views[again].removed; }, kEventMs),
        "the second popup stayed after dismiss");
  return true;
}

bool the_wheel_scrolls_and_the_right_button_opens_the_context_menu() {
  // Mutation: pointer_axis sends no wl_pointer.axis, so the scroller never
  // scrolls.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  Proc* p = h.SpawnPages({{"7", ""}});
  CHECK(p && Loaded(h, p, "7"), "the page didn't load");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 2; }, kStartMs), "no frames");
  h.c->pointer_motion(7, 100, 170);
  h.Pump(100);
  for (int i = 0; i < 3; i++) {
    h.c->pointer_axis(7, 0, 15);
    h.Pump(100);
  }
  CHECK(
      h.WaitFor([&] { return Harness::Saw(p, {"PAGE 7", "\"t\":\"scroll\""}); },
                kEventMs),
      "the wheel didn't scroll the list");
  CHECK(Harness::Saw(p, {"PAGE 7", "\"t\":\"wheel\"", "\"dy\":"}),
        "no wheel event");
  h.Click(7, 300, 200, BTN_RIGHT);
  CHECK(h.WaitFor(
            [&] {
              return Harness::Saw(p, {"PAGE 7", "contextmenu", "\"x\":300"});
            },
            kEventMs),
        "the right button didn't fire contextmenu");
  CHECK(h.WaitFor([&] { return h.Popup(7) != 0; }, kEventMs),
        "no context menu popup");
  uint32_t menu = h.Popup(7);
  h.c->dismiss_popups(7);
  CHECK(h.WaitFor([&] { return h.views[menu].removed; }, kEventMs),
        "the context menu stayed after dismiss");
  // Dismissed, the menu leaves no grab behind: the page takes clicks again.
  h.Click(7, 333, 44);
  CHECK(h.WaitFor(
            [&] {
              return Harness::Saw(p, {"PAGE 7", "pointerdown", "\"x\":333"});
            },
            kEventMs),
        "the page lost clicks after the menu was dismissed");
  return true;
}

bool typing_reaches_the_focused_field() {
  // Mutation: keyboard_focus(area, false) is ignored, so the "z" typed after
  // it reaches area 9's field.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  h.c->set_size(9, 400, 300, 1);
  Proc* a = h.SpawnPages({{"7", ""}});
  Proc* b = h.SpawnPages({{"9", ""}});
  CHECK(a && b, "no clients");
  CHECK(Loaded(h, a, "7") && Loaded(h, b, "9"), "pages didn't load");
  h.c->keyboard_focus(7, true);
  h.Click(7, 120, 71);  // the text field
  h.Type("Hello oc");
  CHECK(
      h.WaitFor(
          [&] { return Harness::Saw(a, {"PAGE 7", "\"value\":\"Hello oc\""}); },
          kEventMs),
      "the text didn't reach area 7's field");
  CHECK(!Harness::Saw(b, {"\"t\":\"input\""}), "area 9's field got keys");
  // Focus moves to the other client.
  h.Click(9, 120, 71);
  h.c->keyboard_focus(9, true);
  h.Type("ok");
  CHECK(
      h.WaitFor([&] { return Harness::Saw(b, {"PAGE 9", "\"value\":\"ok\""}); },
                kEventMs),
      "the text didn't reach area 9's field");
  CHECK(!Harness::Saw(a, {"\"value\":\"Hello oco"}),
        "area 7 kept the keyboard");
  // Unfocused: keys go nowhere.
  h.c->keyboard_focus(9, false);
  h.Type("z");
  h.Pump(800);
  CHECK(!Harness::Saw(b, {"\"value\":\"okz\""}),
        "keys reached an unfocused page");
  CHECK(!Harness::Saw(a, {"z\""}), "keys reached area 7");
  return true;
}

bool a_client_that_sends_garbage_is_dropped_and_the_compositor_goes_on() {
  // Mutation: shm create_buffer skips the max_buffer_pixels check, so the
  // big-buffer client is never dropped.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  Proc* good = h.SpawnPages({{"7", ""}});
  CHECK(good, "no client");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 3; }, kStartMs),
        "the good client isn't drawing");
  const char* modes[] = {"surfaces",
                         "popups",
                         "big-buffer",
                         "big-pool",
                         "destroyed-object",
                         "bad-version",
                         "destroy-mid-commit",
                         "close-mid-request",
                         "garbage",
                         "object-flood",
                         "big-side",
                         "pools",
                         "pool-fds",
                         "buffers",
                         "pointers",
                         "keyboards",
                         "data-devices"};
  for (const char* mode : modes) {
    printf("TEST hostile mode %s\n", mode);
    Proc* bad = h.Spawn(OC_HOSTILE_CLIENT, {mode});
    CHECK(bad, "%s: no hostile client", mode);
    int id = bad->client_id;
    CHECK(h.WaitFor(
              [&] {
                for (int g : h.gone)
                  if (g == id)
                    return true;
                return false;
              },
              10000),
          "%s: the hostile client wasn't dropped", mode);
    int before = h.frames[7];
    CHECK(h.WaitFor([&] { return h.frames[7] >= before + 5; }, 5000),
          "%s: the good client stopped drawing (%d frames)", mode,
          h.frames[7] - before);
  }
  for (int g : h.gone)
    CHECK(g != good->client_id, "the good client was dropped");
  CHECK(h.Toplevels(7) == 1, "area 7 lost its page");
  for (auto& [id, v] : h.views)
    CHECK(v.area == 7, "a hostile client's view was reported (area %lld)",
          (long long)v.area);
  return true;
}

bool a_client_that_commits_without_waiting_is_paced_by_the_embedder() {
  // Mutation: a commit is copied and delivered even while the view's last
  // frame isn't presented, so all 300 frames arrive.
  Harness h;
  h.auto_present = false;
  h.c->set_size(99, 64, 64, 1);
  Proc* flood = h.Spawn(OC_HOSTILE_CLIENT, {"flood"}, {99});
  CHECK(flood, "no client");
  CHECK(h.WaitFor([&] { return Harness::Saw(flood, {"FLOODED"}); }, kEventMs),
        "the client didn't flood");
  h.Pump(300);
  CHECK(h.frames[99] == 1, "%d frames before any was presented, not 1",
        h.frames[99]);
  for (int i = 0; i < 5; i++) {
    h.c->view_presented(99, h.last_view[99]);
    h.Pump(50);
  }
  // One frame per present: the newest buffer was kept, the others released.
  CHECK(h.frames[99] >= 2 && h.frames[99] <= 6, "%d frames for 5 presents",
        h.frames[99]);
  return true;
}

bool a_held_buffer_never_replaces_a_newer_frame() {
  // Mutation: Hold keeps the buffer it already holds and releases the new
  // one, so the present brings B (80), not C (120).
  // (Round 2: nothing is copied before a present, so A alone arrives first;
  // B is replaced by C while held, and the present brings C, by its pixels.
  // The first round's mutation, the direct copy keeping the held buffer,
  // can't happen in this order any more.)
  Harness h;
  h.auto_present = false;
  h.c->set_size(98, 64, 64, 1);
  Proc* p = h.Spawn(OC_HOSTILE_CLIENT, {"stale"}, {98});
  CHECK(p, "no client");
  CHECK(h.WaitFor([&] { return Harness::Saw(p, {"COMMITTED"}); }, kEventMs),
        "the client didn't commit A, B and C");
  h.Pump(200);
  CHECK(h.frames[98] == 1, "%d frames before A was presented, not 1 (A)",
        h.frames[98]);
  CHECK(h.last_pixel[98] == 40, "the first frame is %d, not A (40)",
        h.last_pixel[98]);
  h.c->view_presented(98, h.last_view[98]);
  h.Pump(200);
  CHECK(h.frames[98] == 2, "%d frames after A was presented, not 2 (A, C)",
        h.frames[98]);
  CHECK(h.last_pixel[98] == 120, "the frame after A is %d, not C (120)",
        h.last_pixel[98]);
  h.c->view_presented(98, h.last_view[98]);
  h.Pump(200);
  CHECK(h.frames[98] == 2, "%d frames after C was presented: B came after C",
        h.frames[98]);
  return true;
}

bool more_clients_than_the_limit_are_refused() {
  // Mutation: add_client ignores max_clients, so the fourth is accepted.
  oc::Limits limits;
  limits.max_clients = 3;
  Harness h(limits);
  std::vector<int> fds, ids;
  for (int i = 0; i < 3; i++) {
    int id = 0;
    int fd = h.c->add_client(&id);
    CHECK(fd >= 0, "client %d refused", i);
    fds.push_back(fd);
    ids.push_back(id);
  }
  int id = 0;
  int extra = h.c->add_client(&id);
  if (extra >= 0)
    close(extra);
  CHECK(extra < 0, "a fourth client was accepted");
  h.c->remove_client(ids[0]);
  int again = h.c->add_client(&id);
  CHECK(again >= 0, "no room after remove_client");
  close(again);
  for (int fd : fds)
    close(fd);
  // Hang-ups: fds[1], fds[2] and `again`; ids[0] was removed by the host.
  CHECK(h.WaitFor([&] { return h.gone.size() >= 3; }, 2000),
        "client_gone %zu times for 3 hang-ups", h.gone.size());
  h.Pump(100);
  CHECK(h.gone.size() == 3, "client_gone %zu times for 3 hang-ups",
        h.gone.size());
  for (int g : h.gone)
    CHECK(g != ids[0], "client_gone for a removed client");
  return true;
}

// A page in area 7 with the keyboard and the host clipboard set.
void FocusedArea(Harness& h) {
  h.c->set_size(7, 400, 300, 1);
  h.c->set_host_selection("oc-clip");
  h.c->keyboard_focus(7, true);
}

bool a_client_that_exits_while_its_popup_has_the_keyboard_leaves_the_app_up() {
  // Mutation: Alive() is true for a client being destroyed and
  // SendSelectionOffer drops its `!cs->client` check, so the popup's
  // destruction moves focus to its page and the clipboard offer is made for
  // a null wl_client (SEGV). (Each alone is caught by the other.)
  Harness h;
  FocusedArea(h);
  // The client exits with its popup, page and data device alive.
  Proc* a = h.Hostile("grab-exit", 7);
  CHECK(a, "no client");
  CHECK(h.WaitFor([&] { return h.Gone(a->client_id); }, kEventMs),
        "the client that exited wasn't reported gone");
  CHECK(h.Toplevels(7) == 0 && h.Popup(7) == 0,
        "the gone client's views are still reported");
  Proc* d = h.Hostile("claim", 7);
  CHECK(d && h.WaitSaw(d, {"SHOWN"}), "a new page in area 7 wasn't shown");
  return true;
}

bool a_client_removed_while_its_popup_has_the_keyboard_leaves_the_app_up() {
  // Mutation: as above (Alive() true, no `!cs->client` check);
  // remove_client's wl_client_destroy takes the same path (SEGV).
  Harness h;
  FocusedArea(h);
  Proc* b = h.Hostile("grab-wait", 7);
  CHECK(b, "no second client");
  CHECK(h.WaitSaw(b, {"READY"}), "the second client didn't get ready");
  CHECK(h.WaitFor([&] { return h.Toplevels(7) == 1 && h.Popup(7) != 0; },
                  kEventMs),
        "the second client's page and popup weren't shown");
  h.Pump(300);
  h.c->remove_client(b->client_id);
  CHECK(h.WaitFor([&] { return h.Toplevels(7) == 0 && h.Popup(7) == 0; },
                  kEventMs),
        "the removed client's views are still reported");
  // And the compositor goes on.
  Proc* d = h.Hostile("claim", 7);
  CHECK(d && h.WaitSaw(d, {"SHOWN"}), "a new page in area 7 wasn't shown");
  return true;
}

bool a_page_is_shown_only_in_an_area_expected_for_its_client() {
  // Mutation: TlSetAppId ignores the expected areas, so the squatter's page
  // in area 5 is shown.
  Harness h;
  h.c->set_size(5, 200, 200, 1);
  h.c->set_size(6, 200, 200, 1);
  // Area 5 belongs to a client that hasn't made its page yet.
  int owner = 0;
  int owner_fd = h.c->add_client(&owner);
  CHECK(owner_fd >= 0, "no owner client");
  h.c->expect_area(owner, 5);
  Proc* squat = h.Spawn(OC_HOSTILE_CLIENT, {"claim", "5"}, {});
  Proc* other = h.Spawn(OC_HOSTILE_CLIENT, {"claim", "5"}, {6});
  Proc* unsized = h.Hostile("claim", 8);  // expected, never sized
  Proc* good = h.Hostile("claim", 6);
  CHECK(squat && other && unsized && good, "no clients");
  for (Proc* p : {squat, other, unsized, good})
    CHECK(h.WaitFor(
              [&] {
                return Harness::Saw(p, {"CLOSED"}) ||
                       Harness::Saw(p, {"SHOWN"});
              },
              kEventMs),
          "client %d didn't finish its claim", p->client_id);
  close(owner_fd);
  CHECK(Harness::Saw(squat, {"CLOSED"}),
        "a client expected nowhere took area 5");
  CHECK(Harness::Saw(other, {"CLOSED"}),
        "a client expected in area 6 took area 5");
  CHECK(Harness::Saw(unsized, {"CLOSED"}),
        "a page was shown in area 8, which was never sized");
  CHECK(Harness::Saw(good, {"SHOWN"}), "the expected page wasn't shown");
  for (auto& [id, v] : h.views)
    CHECK(v.area == 6, "a view was reported in area %lld", (long long)v.area);
  CHECK(h.Toplevels(6) == 1, "area 6 has %d pages", h.Toplevels(6));
  return true;
}

bool copies_cost_pixels_not_stride() {
  // Mutation: ReadShmPixels reads stride * (height - 1) + width * 4 bytes, so
  // each copy of the 64x64 buffer with a 2 MiB stride reads 126 MiB and the
  // main loop stalls for seconds.
  Harness h;
  h.c->set_size(97, 64, 64, 1);
  Proc* p = h.Hostile("big-stride", 97);
  CHECK(p, "no client");
  h.ResetStall();
  bool flooded = h.WaitSaw(p, {"FLOODED"});
  h.Pump(500);
  CHECK(flooded, "the client didn't finish its commits");
  CHECK(h.frames[97] >= 1, "no frame");
  CHECK(h.max_gap_us < 1000000, "the main loop was blocked for %lld ms",
        (long long)(h.max_gap_us / 1000));
  return true;
}

bool a_view_never_presented_is_copied_once() {
  // Mutation: the 100 ms frame-callback timeout also ends the wait for a
  // present, so a client that waits for each callback is copied 10 times a
  // second with nothing presented.
  Harness h;
  h.auto_present = false;
  h.c->set_size(96, 64, 64, 1);
  Proc* p = h.Hostile("callback-flood", 96);
  CHECK(p, "no client");
  CHECK(h.WaitSaw(p, {"DONE"}), "the client's frame callbacks stalled");
  h.Pump(300);
  CHECK(h.frames[96] == 1, "%d frames with none presented, not 1",
        h.frames[96]);
  h.c->view_presented(96, h.last_view[96]);
  h.Pump(300);
  CHECK(h.frames[96] == 2, "%d frames after the present, not 2", h.frames[96]);
  CHECK(h.last_pixel[96] == 1, "the present brought %d, not the newest (1)",
        h.last_pixel[96]);
  return true;
}

bool copies_are_capped_per_view_and_per_client() {
  // Mutation: the copy gate always allows, so with presents at once every
  // one of the 300 commits is copied.
  {
    oc::Limits limits;
    limits.max_copies_per_second = 5;
    Harness h(limits);
    h.c->set_size(99, 64, 64, 1);
    Proc* p = h.Spawn(OC_HOSTILE_CLIENT, {"flood"}, {99});
    CHECK(p && h.WaitSaw(p, {"FLOODED"}), "the client didn't flood");
    h.Pump(200);
    int first = h.frames[99];
    CHECK(first >= 1 && first <= 5,
          "%d frames in the first second, with 5 copies a second allowed",
          first);
    h.Pump(1500);  // the held, newest buffer comes in the next second
    CHECK(h.frames[99] > first && h.frames[99] <= first + 5,
          "%d frames after the first second, from %d", h.frames[99], first);
  }
  {
    oc::Limits limits;
    limits.max_copy_bytes_per_second = 64 * 64 * 4 * 3;  // 3 frames
    Harness h(limits);
    h.c->set_size(99, 64, 64, 1);
    Proc* p = h.Spawn(OC_HOSTILE_CLIENT, {"flood"}, {99});
    CHECK(p && h.WaitSaw(p, {"FLOODED"}), "the client didn't flood");
    h.Pump(200);
    int first = h.frames[99];
    CHECK(first >= 1 && first <= 3,
          "%d frames in the first second, with 3 frames' bytes allowed", first);
    h.Pump(1500);
    CHECK(h.frames[99] > first && h.frames[99] <= first + 3,
          "%d frames after the first second, from %d", h.frames[99], first);
  }
  return true;
}

bool a_view_mapped_again_and_again_is_paced() {
  // Mutation: a map is never held, so each of the 60 unmaps and maps is
  // reported (view_added 61 times).
  Harness h;  // max_maps_per_second 10
  h.c->set_size(95, 64, 64, 1);
  Proc* p = h.Hostile("remap", 95);
  CHECK(p, "no client");
  gint64 start = g_get_monotonic_time();
  CHECK(h.WaitSaw(p, {"REMAPPED"}), "the client didn't finish");
  h.Pump(100);
  int seconds = (int)((g_get_monotonic_time() - start) / 1000000) + 1;
  CHECK(h.added_count[95] <= 10 * seconds,
        "%d maps in %d s, with 10 a second allowed", h.added_count[95],
        seconds);
  return true;
}

bool cursor_copies_are_paced() {
  // Mutation: every cursor commit is copied at once, so 300 cursor images
  // reach the embedder.
  oc::Limits limits;
  limits.max_copies_per_second = 5;
  Harness h(limits);
  h.c->set_size(94, 200, 200, 1);
  Proc* p = h.Hostile("cursor-flood", 94);
  CHECK(p && h.WaitSaw(p, {"MAPPED"}), "the page wasn't shown");
  h.Pump(100);
  h.c->pointer_motion(94, 50, 50);
  CHECK(h.WaitSaw(p, {"FLOODED"}), "the client didn't flood its cursor");
  h.Pump(200);
  int first = h.cursors;
  CHECK(first >= 1 && first <= 5,
        "%d cursor images in the first second, with 5 allowed", first);
  h.Pump(1500);  // the newest, held, comes in the next second
  CHECK(h.cursors > first && h.cursors <= first + 5,
        "%d cursor images after the first second, from %d", h.cursors, first);
  return true;
}

bool a_client_that_died_under_the_pointer_is_destroyed_once() {
  // Mutation: the flush after an event runs at once, inside the call. It then
  // destroys the dead client before pointer_motion returns, the teardown
  // moves the pointer, and the flush inside that destroys the same client
  // again: a double free on libwayland 1.22. The check that the view is still
  // there pins it on any version.
  Harness h;
  h.c->set_size(94, 200, 200, 1);
  Proc* p = h.Hostile("cursor-flood", 94);
  CHECK(p && h.WaitSaw(p, {"MAPPED"}), "the page wasn't shown");
  h.Pump(100);
  h.c->pointer_motion(94, 50, 50);
  CHECK(h.WaitSaw(p, {"FLOODED"}), "the pointer never entered the page");
  h.Pump(100);
  // Dead before the main loop runs again: the next write is what finds out.
  g_subprocess_force_exit(p->process);
  CHECK(g_subprocess_wait(p->process, nullptr, nullptr), "no exit");
  h.c->pointer_motion(94, 60, 60);
  CHECK(h.Toplevels(94) == 1, "the client was destroyed inside the call");
  CHECK(h.WaitFor([&] { return !h.gone.empty(); }, kEventMs),
        "the dead client was never reported gone");
  h.Pump(100);
  CHECK(h.gone.size() == 1, "the client was gone %zu times", h.gone.size());
  return true;
}

bool the_clipboard_goes_only_to_the_focused_page_and_only_into_a_pipe() {
  // Mutation: OfferReceive writes to any fd, from any offer, focused or not:
  // the regular file and the old offer both get the text.
  Harness h;
  h.c->set_size(93, 64, 64, 1);
  h.c->set_host_selection("oc-clip-text");
  Proc* p = h.Hostile("clipboard", 93);
  CHECK(p && h.WaitSaw(p, {"MAPPED"}), "the page wasn't shown");
  h.c->keyboard_focus(93, true);
  CHECK(h.WaitSaw(p, {"FILE"}), "the client didn't paste");
  h.c->keyboard_focus(93, false);
  CHECK(h.WaitSaw(p, {"STALE"}), "the client didn't try the old offer");
  CHECK(Harness::Saw(p, {"PIPE oc-clip-text"}),
        "the focused page didn't get the clipboard");
  CHECK(Harness::Saw(p, {"FILE 0"}), "the clipboard was written to a file");
  CHECK(Harness::Saw(p, {"STALE 0"}),
        "the old offer still worked after the keyboard left");
  return true;
}

bool a_dismiss_in_an_unfocused_area_gives_no_keys_or_clipboard() {
  // Mutation: DismissPopups gives the popup full keyboard focus, so the page
  // gets the key the user holds and a clipboard offer.
  Harness h;
  h.c->set_size(92, 200, 200, 1);
  h.c->set_size(91, 200, 200, 1);
  h.c->set_host_selection("secret");
  h.c->keyboard_focus(91, true);  // the user is elsewhere
  Proc* p = h.Hostile("grab-dismiss", 92);
  CHECK(p && h.WaitSaw(p, {"READY"}), "the popup wasn't shown");
  h.c->key(KEY_LEFTCTRL, true);
  h.c->key(KEY_A, true);
  h.c->dismiss_popups(92);
  bool done = h.WaitSaw(p, {"ENTERS"}, 5000);
  h.c->key(KEY_A, false);
  h.c->key(KEY_LEFTCTRL, false);
  CHECK(done, "the popup was never closed");
  CHECK(Harness::Saw(p, {"KEYS 0"}), "the dismissed page saw a held key");
  CHECK(Harness::Saw(p, {"OFFERS 0"}),
        "the dismissed page was offered the clipboard");
  // (Round 3) Mutation: the quiet enter still sends modifiers, so the page
  // sees the Ctrl the user holds elsewhere.
  CHECK(Harness::Saw(p, {"MODS 0"}), "the dismissed page saw a held modifier");
  return true;
}

bool a_popup_made_again_on_the_same_surface_can_be_dismissed() {
  // Mutation: a new popup role keeps the old one's `dismissed`, so the second
  // dismiss skips it and it never closes.
  Harness h;
  h.c->set_size(90, 200, 200, 1);
  Proc* p = h.Hostile("popup-reuse", 90);
  CHECK(p && h.WaitSaw(p, {"OPEN 1"}), "the first popup wasn't shown");
  h.Pump(100);
  h.c->dismiss_popups(90);
  CHECK(h.WaitSaw(p, {"DONE 1"}, 3000), "the first popup wasn't closed");
  CHECK(h.WaitSaw(p, {"OPEN 2"}), "the second popup wasn't shown");
  h.Pump(100);
  h.c->dismiss_popups(90);
  CHECK(h.WaitSaw(p, {"DONE 2"}, 3000),
        "the popup made again on the same surface was never closed");
  return true;
}

bool a_popup_is_reported_inside_the_area_whatever_it_draws() {
  // Mutation: ReportMove reports the client's own window geometry, so the
  // popup's geometry is (-5000,-5000) 100000x100000.
  Harness h;
  h.c->set_size(89, 200, 150, 1);
  Proc* p = h.Hostile("wild-popup", 89);
  CHECK(p && h.WaitSaw(p, {"POPUP"}), "the popup wasn't shown");
  CHECK(h.WaitSaw(p, {"AFTER"}), "the client didn't go on drawing");
  uint32_t popup = h.Popup(89, false);  // closed by now, live or not
  CHECK(popup && h.views[popup].placed, "no popup was reported");
  const oc::ViewRect g = h.views[popup].geometry;
  h.Pump(200);
  printf("TEST popup geometry %d,%d %dx%d\n", g.x, g.y, g.width, g.height);
  CHECK(Inside(g, 200, 150),
        "popup geometry %d,%d %dx%d leaves [0,200]x[0,150]", g.x, g.y, g.width,
        g.height);
  CHECK(Harness::Saw(p, {"AFTER 1"}), "the popup wasn't sent popup_done");
  CHECK(h.views[popup].removed, "the popup is still shown after popup_done");
  CHECK(h.frames_by_view[popup] == h.frames_at_removal[popup],
        "%d frames of the popup after it was closed",
        h.frames_by_view[popup] - h.frames_at_removal[popup]);
  return true;
}

bool a_page_made_again_and_again_is_paced() {
  // Mutation: maps are paced only per surface, so a client that makes a new
  // wl_surface for each page is mapped every time (61 view_added).
  for (const char* mode : {"resurface", "retoplevel"}) {
    Harness h;  // 10 maps a second per surface, 20 per client
    h.c->set_size(88, 64, 64, 1);
    Proc* p = h.Hostile(mode, 88);
    CHECK(p, "%s: no client", mode);
    gint64 start = g_get_monotonic_time();
    CHECK(h.WaitSaw(p, {"RECREATED"}), "%s: the client didn't finish", mode);
    h.Pump(100);
    int seconds = (int)((g_get_monotonic_time() - start) / 1000000) + 1;
    printf("TEST %s: %d maps in %d s\n", mode, h.added_count[88], seconds);
    CHECK(h.added_count[88] <= 20 * seconds,
          "%s: %d maps in %d s, with 20 a second allowed per client", mode,
          h.added_count[88], seconds);
  }
  return true;
}

bool a_tall_narrow_buffer_is_charged_for_its_rows() {
  // Mutation: a copy is charged width*height*4 bytes only, so the 1x16384
  // buffer (64 KiB of pixels on 16384 rows 4096 bytes apart) is copied up to
  // 240 times a second within a 16 MiB budget.
  oc::Limits limits;
  limits.max_copy_bytes_per_second = 16 << 20;
  Harness h(limits);
  h.c->set_size(87, 64, 64, 1);
  Proc* p = h.Hostile("tall-stride", 87);
  CHECK(p, "no client");
  h.ResetStall();
  CHECK(h.WaitSaw(p, {"FLOODED"}), "the client didn't flood");
  h.Pump(200);
  printf("TEST tall buffer: %d copies, main loop blocked %lld ms at most\n",
         h.frames[87], (long long)(h.max_gap_us / 1000));
  CHECK(h.frames[87] >= 1 && h.frames[87] <= 2,
        "%d copies of 16384 scattered rows in the first second, with 16 MiB "
        "allowed",
        h.frames[87]);
  CHECK(h.max_gap_us < 1000000, "the main loop was blocked for %lld ms",
        (long long)(h.max_gap_us / 1000));
  return true;
}

bool a_page_binds_whatever_the_order_of_set_size_and_expect_area() {
  // Mutation: the area is decided only at set_app_id, so a page whose area
  // is expected and sized after that is closed.
  Harness h;
  Proc* late = h.Spawn(OC_HOSTILE_CLIENT, {"claim-wait", "86"}, {});
  Proc* reverse = h.Spawn(OC_HOSTILE_CLIENT, {"claim-wait", "85"}, {});
  Proc* never = h.Spawn(OC_HOSTILE_CLIENT, {"claim-wait", "84"}, {});
  CHECK(late && reverse && never, "no clients");
  for (Proc* p : {late, reverse, never})
    CHECK(h.WaitSaw(p, {"WAITING"}), "client %d didn't make its toplevel",
          p->client_id);
  h.Pump(100);  // their set_app_id has been handled
  h.c->expect_area(late->client_id, 86);
  h.c->set_size(86, 64, 64, 1);
  h.c->set_size(85, 64, 64, 1);
  h.c->expect_area(reverse->client_id, 85);
  h.c->set_size(84, 64, 64, 1);  // never expected for anyone
  for (Proc* p : {late, reverse, never})
    CHECK(h.WaitFor(
              [&] {
                return Harness::Saw(p, {"CLOSED"}) ||
                       Harness::Saw(p, {"SHOWN"});
              },
              kEventMs),
          "client %d didn't finish", p->client_id);
  CHECK(Harness::Saw(late, {"SHOWN"}),
        "expect_area then set_size after set_app_id: the page was closed");
  CHECK(Harness::Saw(reverse, {"SHOWN"}),
        "set_size then expect_area after set_app_id: the page was closed");
  CHECK(Harness::Saw(never, {"CLOSED"}),
        "a page in an area never expected for it was shown");
  CHECK(h.Toplevels(84) == 0, "area 84 has a page");
  return true;
}

bool a_page_repeats_keys_at_the_hosts_rate_with_the_hosts_locks() {
  // Mutation: SeatGetKeyboard tells every page repeat_info(0, 0), as before
  // (repeat was the host's own presses): the page never repeats a held key.
  // Or set_locks leaves the state alone: the page types lower case with the
  // host's Caps Lock on.
  Harness h;
  h.c->set_size(80, 64, 64, 1);
  h.c->set_repeat_info(30, 400);
  Proc* p = h.Hostile("keyboard-state", 80);
  CHECK(p && h.WaitSaw(p, {"READY"}), "the page wasn't shown");
  CHECK(Harness::Saw(p, {"REPEAT 30 400"}),
        "the page wasn't told the host's repeat");
  h.c->set_repeat_info(20, 500);
  CHECK(h.WaitSaw(p, {"REPEAT 20 500"}, 3000),
        "the page wasn't told the host's new repeat");
  h.c->keyboard_focus(80, true);
  h.c->set_locks(true, false, 1);
  // xkb's Lock is the second real modifier; the US keymap has one layout,
  // so layout 1 wraps to 0.
  CHECK(h.WaitSaw(p, {"LOCKED 2 LAYOUT 0"}, 3000),
        "the page wasn't told the host's Caps Lock");
  h.c->set_locks(false, false, 0);
  CHECK(h.WaitSaw(p, {"LOCKED 0 LAYOUT 0"}, 3000),
        "the page wasn't told Caps Lock went off");
  return true;
}

bool the_hosts_keyboard_leaves_nothing_on_a_queue_nobody_reads() {
  // Mutation: HostWaylandKeyboard::Start leaves its proxies on its private
  // queue (no wl_proxy_set_queue(..., nullptr)), which nothing dispatches
  // while the app runs: every key typed in the app piles up there, and the
  // repeat the host sets later never arrives.
  Harness h;
  h.c->set_size(81, 64, 64, 1);
  Proc* p = h.Hostile("host-keyboard", 81);
  CHECK(p && h.WaitSaw(p, {"READY"}), "the page or its host keyboard failed");
  h.c->set_repeat_info(33, 300);
  h.c->keyboard_focus(81, true);
  for (int i = 0; i < 20; i++) {
    h.c->key(KEY_A, true);
    h.c->key(KEY_A, false);
  }
  CHECK(h.WaitSaw(p, {"STRANDED"}, 5000), "the page didn't see its 40 keys");
  CHECK(Harness::Saw(p, {"STRANDED 0"}),
        "the host keyboard's events piled up on its private queue");
  CHECK(h.WaitSaw(p, {"HOST REPEAT 33 300 KEYMAP 1"}, 3000),
        "the host keyboard missed the host's new repeat");
  return true;
}

// The scroll events `p` was sent from line `from` on, joined by commas.
std::string Scrolled(const Proc* p, size_t from) {
  std::string all;
  for (size_t i = from; i < p->lines.size(); i++)
    all += (all.empty() ? "" : ",") + p->lines[i];
  return all;
}

// A page (a hostile_client.c mode) that says each scroll event, with the
// pointer on it; `*from`: its first line about scrolling.
Proc* AxisPage(Harness& h, const char* mode, int64_t area, size_t* from) {
  h.c->set_size(area, 64, 64, 1);
  Proc* p = h.Hostile(mode, area);
  if (!p || !h.WaitSaw(p, {"READY"})) return nullptr;
  h.c->pointer_motion(area, 20, 20);
  if (!h.WaitSaw(p, {"ENTERED"}, 3000)) return nullptr;
  h.Pump(100);
  *from = p->lines.size();
  return p;
}

bool a_finger_scroll_is_no_wheel_and_ends_with_a_stop() {
  // Mutation: pointer_finger_axis sends what pointer_axis does (the wheel
  // source and steps), or pointer_finger_stop sends nothing: a page takes
  // the fingers for a wheel, or never learns that they lifted.
  Harness h;
  size_t from = 0;
  Proc* p = AxisPage(h, "axis", 82, &from);
  CHECK(p, "the page wasn't shown");
  // Fingers put down and lifted, no scroll between: nothing to end.
  h.c->pointer_finger_stop(82);
  h.c->pointer_finger_axis(82, 0, 6);
  h.c->pointer_finger_axis(82, -2, 1);
  h.c->pointer_finger_stop(82);
  // Another area's, and not numbers: nothing.
  h.c->pointer_finger_axis(83, 0, 1);
  h.c->pointer_finger_axis(82, 0, NAN);
  h.c->pointer_finger_axis(82, 0, 0);
  h.c->pointer_finger_stop(82);
  // The next gesture stops only what it scrolled; the wheel is as before.
  h.c->pointer_finger_axis(82, 0, 4);
  h.c->pointer_finger_stop(82);
  h.c->pointer_axis(82, 0, 15);
  h.WaitSaw(p, {"DISCRETE 0 2"}, 3000);
  h.Pump(200);
  const std::string got = Scrolled(p, from), want =
      "SOURCE 1,AXIS 0 384,FRAME,"
      "SOURCE 1,AXIS 0 64,FRAME,SOURCE 1,AXIS 1 -128,FRAME,"
      "SOURCE 1,STOP 0,STOP 1,FRAME,"
      "SOURCE 1,AXIS 0 256,FRAME,SOURCE 1,STOP 0,FRAME,"
      "SOURCE 0,DISCRETE 0 2,AXIS 0 3840,FRAME";
  CHECK(got == want, "the page was sent %s", got.c_str());
  return true;
}

bool small_finger_scrolls_add_up() {
  // Mutation: pointer_finger_axis keeps no rest, or sends the parts of a
  // pixel as they come: WebKitGTK drops the part of a pixel from each, so
  // 100 scrolls of 0.4 px leave the list where it was.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  Proc* p = h.SpawnPages({{"7", ""}});
  CHECK(p && Loaded(h, p, "7"), "the page didn't load");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 2; }, kStartMs), "no frames");
  h.c->pointer_motion(7, 100, 170);
  h.Pump(100);
  for (int i = 0; i < 100; i++) {
    h.c->pointer_finger_axis(7, 0, 0.4);
    h.Pump(5);
  }
  CHECK(h.WaitSaw(p, {"\"t\":\"scroll\"", "\"top\":40"}, 5000),
        "100 scrolls of 0.4 px didn't move the list by 40");
  for (int i = 0; i < 100; i++) {
    h.c->pointer_finger_axis(7, 0, -0.3);
    h.Pump(5);
  }
  h.c->pointer_finger_stop(7);
  CHECK(h.WaitSaw(p, {"\"t\":\"scroll\"", "\"top\":10"}, 5000),
        "100 scrolls of -0.3 px didn't move it back by 30");
  h.Pump(500);
  for (auto it = p->lines.rbegin(); it != p->lines.rend(); ++it)
    if (it->find("\"scroll\"") != std::string::npos) {
      CHECK(it->find("\"top\":10") != std::string::npos,
            "the list went on to %s", it->c_str());
      break;
    }
  return true;
}

bool a_diagonal_finger_scroll_moves_a_list_both_ways() {
  // Mutation: pointer_finger_axis sends both axes in one frame: after two
  // such events WebKitGTK scrolls a list inside the page only the way they
  // mostly went, and only sideways if they went both ways alike.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  Proc* p = h.SpawnPages({{"7", "#wide"}});
  CHECK(p && Loaded(h, p, "7"), "the page didn't load");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 2; }, kStartMs), "no frames");
  h.c->pointer_motion(7, 100, 170);
  h.Pump(100);
  for (int i = 0; i < 40; i++) {
    h.c->pointer_finger_axis(7, 1, 1);
    h.Pump(5);
  }
  CHECK(h.WaitSaw(p, {"\"scroll\"", "\"top\":40", "\"left\":40"}, 5000),
        "40 px down and right didn't come to 40,40");
  for (int i = 0; i < 10; i++) {
    h.c->pointer_finger_axis(7, 2, -2);
    h.Pump(5);
  }
  CHECK(h.WaitSaw(p, {"\"scroll\"", "\"top\":20", "\"left\":60"}, 5000),
        "20 px up and right didn't come to 60,20");
  // One way more than the other: both ways too.
  for (int i = 0; i < 10; i++) {
    h.c->pointer_finger_axis(7, 2, 1);
    h.Pump(5);
  }
  CHECK(h.WaitSaw(p, {"\"scroll\"", "\"top\":30", "\"left\":80"}, 5000),
        "20 px right and 10 down didn't come to 80,30");
  return true;
}

bool a_finger_scroll_leaves_nothing_to_the_next_one() {
  // Mutation: pointer_finger_stop keeps the part of a pixel: the second
  // gesture of 1.4 px moves the page by 2.
  Harness h;
  size_t from = 0;
  Proc* p = AxisPage(h, "axis", 82, &from);
  CHECK(p, "the page wasn't shown");
  for (int i = 0; i < 2; i++) {
    h.c->pointer_finger_axis(82, 0, 1.4);
    h.c->pointer_finger_stop(82);
  }
  CHECK(h.WaitFor([&] { return p->lines.size() >= from + 12; }, 3000),
        "two gestures came as %s", Scrolled(p, from).c_str());
  const std::string got = Scrolled(p, from);
  const std::string one = "SOURCE 1,AXIS 0 64,FRAME,SOURCE 1,STOP 0,FRAME";
  CHECK(got == one + "," + one, "the page was sent %s", got.c_str());
  return true;
}

bool a_finger_scroll_ends_with_the_page_it_was_on() {
  // Mutation: SetPointerFocus doesn't forget the fingers: the page the
  // pointer comes to gets the part of a pixel and the stop of a scroll
  // that was another page's.
  Harness h;
  size_t from = 0, from2 = 0;
  Proc* one = AxisPage(h, "axis", 82, &from);
  CHECK(one, "the first page wasn't shown");
  h.c->pointer_finger_axis(82, 4.4, 4.4);
  Proc* two = AxisPage(h, "axis", 83, &from2);
  CHECK(two, "the second page wasn't shown");
  h.c->pointer_finger_axis(83, 0, 0.4);
  h.c->pointer_finger_stop(83);
  h.c->pointer_finger_axis(83, 0, 4);
  CHECK(h.WaitSaw(two, {"AXIS 0 256"}, 3000), "no scroll came");
  h.Pump(200);
  const std::string got = Scrolled(two, from2);
  CHECK(got == "SOURCE 1,AXIS 0 256,FRAME", "the second page was sent %s",
        got.c_str());
  return true;
}

bool a_finger_scroll_reaches_an_old_client_as_its_version_has_it() {
  // Mutation: the version check in pointer_finger_axis or
  // pointer_finger_stop goes: a client that bound the seat at version 4 is
  // sent sources and stops, which came with version 5.
  Harness h;
  size_t from = 0;
  Proc* p = AxisPage(h, "axis-old", 82, &from);
  CHECK(p, "the page wasn't shown");
  h.c->pointer_finger_axis(82, 0, 6);
  h.c->pointer_finger_stop(82);
  h.c->pointer_finger_axis(82, 8, 0);
  CHECK(h.WaitSaw(p, {"AXIS 1 512"}, 3000), "no scroll came");
  h.Pump(200);
  const std::string got = Scrolled(p, from);
  CHECK(got == "AXIS 0 384,AXIS 1 512", "the page was sent %s", got.c_str());
  CHECK(!h.Gone(p->client_id), "the page is gone");
  return true;
}

bool a_drag_in_the_page_ends_and_the_page_goes_on() {
  // Mutation: DeviceStartDrag leaves the source alone: the page still gets
  // the pointer, but hears no dragend until its next drag. Without the
  // action it hears one that says the box was copied.
  Harness h;
  h.c->set_size(7, 400, 300, 1);
  Proc* p = h.SpawnPages({{"7", "#drag"}});
  CHECK(p && Loaded(h, p, "7"), "the page didn't load");
  CHECK(h.WaitFor([&] { return h.frames[7] >= 2; }, kStartMs), "no frames");
  // Twice: the second drag begins as the first did.
  for (int round = 1; round <= 2; round++) {
    const size_t from = p->lines.size();
    auto saw = [&](const std::vector<std::string>& parts) {
      return h.WaitFor(
          [&] {
            for (size_t i = from; i < p->lines.size(); i++) {
              bool all = true;
              for (auto& part : parts)
                all = all && p->lines[i].find(part) != std::string::npos;
              if (all) return true;
            }
            return false;
          },
          5000);
    };
    h.c->pointer_motion(7, 300, 150);
    h.Pump(50);
    h.c->pointer_button(7, BTN_LEFT, true);
    h.Pump(50);
    for (int i = 1; i <= 20; i++) {
      h.c->pointer_motion(7, 300 - 5 * i, 150 + 5 * i);
      h.Pump(20);
    }
    CHECK(saw({"\"dragstart\""}), "round %d: no drag began", round);
    // Called off as it starts: the button is still down.
    CHECK(saw({"\"dragend\"", "none"}), "round %d: the drag never ended",
          round);
    h.c->pointer_button(7, BTN_LEFT, false);
    h.Pump(300);
    // The page has the pointer again: it moves with no button, and clicks.
    h.c->pointer_motion(7, 320 + round, 40);
    CHECK(saw({"\"move\"", "\"x\":" + std::to_string(320 + round), "\"bs\":0"}),
          "round %d: the page heard no move after the drag", round);
    h.Click(7, 330 + round, 44);
    CHECK(saw({"\"pointerdown\"", "\"x\":" + std::to_string(330 + round)}),
          "round %d: the page lost clicks after the drag", round);
    CHECK(saw({"\"pointerup\"", "\"x\":" + std::to_string(330 + round)}),
          "round %d: the page lost the click's release", round);
  }
  return true;
}

// Has a hostile_client.c drag page in area 84 start its drags; null if it
// failed. Then the host copies something: the page's selection, whose
// source it destroyed, must not be told.
Proc* DragPage(Harness& h, const char* mode) {
  h.c->set_size(84, 64, 64, 1);
  Proc* p = h.Hostile(mode, 84);
  if (!p || !h.WaitSaw(p, {"READY"})) return nullptr;
  h.c->keyboard_focus(84, true);
  h.c->pointer_motion(84, 20, 20);
  if (!h.WaitSaw(p, {"DRAGGED"}, 5000)) return nullptr;
  h.c->set_host_selection("host");
  // It goes on: the pointer still reaches it.
  h.c->pointer_finger_axis(84, 0, 4);
  return h.WaitSaw(p, {"AXIS 0 256"}, 3000) ? p : nullptr;
}

bool a_client_that_drags_anything_is_answered_and_goes_on() {
  // Mutation: DeviceStartDrag doesn't look for a null source first: the
  // compositor crashes on the drag without one.
  Harness h;
  Proc* p = DragPage(h, "drag");
  CHECK(p, "the page didn't get through its drags");
  CHECK(Harness::Saw(p, {"NULL CANCELLED 0 ACTION -1"}),
        "a drag without a source was answered to one");
  CHECK(Harness::Saw(p, {"REPEATED CANCELLED 3 ACTION 0"}),
        "each of three drags wasn't called off");
  CHECK(Harness::Saw(p, {"SELECTION CANCELLED 1 ACTION 0"}),
        "a drag with the selection's source wasn't called off");
  return true;
}

bool an_old_client_isnt_told_its_drag_was_cancelled() {
  // Mutation: DeviceStartDrag sends `cancelled` to every version: to one
  // before 3 it means that another source replaced this one.
  Harness h;
  Proc* p = DragPage(h, "drag-old");
  CHECK(p, "the page didn't get through its drags");
  for (const char* what : {"NULL", "REPEATED", "SELECTION"})
    CHECK(Harness::Saw(p, {std::string(what) + " CANCELLED 0 ACTION -1"}),
          "%s: a version 2 source was told something", what);
  return true;
}

// A hostile_client.c "pointer" page in `area`, shown with its popup.
Proc* PointerPage(Harness& h, int64_t area) {
  h.c->set_size(area, 200, 200, 1);
  Proc* p = h.Hostile("pointer", area);
  if (!p || !h.WaitSaw(p, {"READY"})) return nullptr;
  return h.WaitFor(
             [&] {
               uint32_t v = h.Popup(area);
               return v && h.views[v].placed;
             },
             kEventMs)
             ? p
             : nullptr;
}

// Whether `p` says `line` (whole) from line `from` on, soon.
bool SaysAfter(Harness& h, const Proc* p, size_t from, const char* line) {
  return h.WaitFor(
      [&] {
        for (size_t i = from; i < p->lines.size(); i++)
          if (p->lines[i] == line) return true;
        return false;
      },
      3000);
}

bool a_press_on_a_page_that_goes_doesnt_hold_the_next_one() {
  // Mutation: ForgetClient and ForgetSurface keep the buttons held on what
  // they forget: the count stays up, so the next page the pointer comes to
  // is held as if pressed, and its popup and other pages get nothing.
  for (const char* how : {"removed", "killed", "unmapped"}) {
    for (bool late_release : {false, true}) {
      printf("TEST the page is %s, %s\n", how,
             late_release ? "released late" : "never released");
      Harness h;
      Proc* a = PointerPage(h, 7);
      Proc* b = PointerPage(h, 9);
      Proc* d = PointerPage(h, 11);
      CHECK(a && b && d, "the pages weren't shown");
      const bool unmapped = strcmp(how, "unmapped") == 0;
      const uint32_t button = unmapped ? BTN_RIGHT : BTN_LEFT;
      h.c->pointer_motion(7, 20, 20);
      h.c->pointer_button(7, button, true);
      CHECK(SaysAfter(h, a, 0,
                      unmapped ? "PRESS right page" : "PRESS left page"),
            "the first page wasn't pressed");
      if (strcmp(how, "removed") == 0) h.c->remove_client(a->client_id);
      if (strcmp(how, "killed") == 0) g_subprocess_force_exit(a->process);
      CHECK(h.WaitFor([&] { return h.Toplevels(7) == 0; }, kEventMs),
            "the first page is still shown");
      if (late_release) h.c->pointer_button(7, button, false);
      // The next page: a move, a click, and its open popup.
      h.c->pointer_motion(9, 30, 30);
      CHECK(SaysAfter(h, b, 0, "ENTER page"), "the pointer never came");
      h.Click(9, 31, 31);
      CHECK(SaysAfter(h, b, 0, "MOVE page 31,31"), "no move came");
      CHECK(SaysAfter(h, b, 0, "PRESS left page"), "no press came");
      CHECK(SaysAfter(h, b, 0, "RELEASE left page"), "no release came");
      h.Click(9, 120, 120);
      CHECK(SaysAfter(h, b, 0, "ENTER popup"),
            "the pointer never reached the popup: the page still holds it");
      CHECK(SaysAfter(h, b, 0, "PRESS left popup"), "the popup wasn't pressed");
      // And a third.
      const size_t from = b->lines.size();
      h.c->pointer_motion(11, 40, 40);
      CHECK(SaysAfter(h, d, 0, "ENTER page"),
            "the pointer never left the second page");
      CHECK(SaysAfter(h, b, from, "LEAVE popup"), "the popup wasn't left");
    }
  }
  return true;
}

bool a_release_for_one_page_leaves_the_press_on_another() {
  // Mutation: one hold for all pages (Motion holds whatever is pressed,
  // whichever page the pointer is on; any release ends it): the second
  // page is never pressed, or loses its press to the first one's release.
  Harness h;
  Proc* a = PointerPage(h, 7);
  Proc* b = PointerPage(h, 9);
  CHECK(a && b, "the pages weren't shown");
  h.c->pointer_motion(7, 20, 20);
  h.c->pointer_button(7, BTN_LEFT, true);
  CHECK(SaysAfter(h, a, 0, "PRESS left page"), "the first page wasn't pressed");
  // Its release is late: the next page is pressed first.
  h.c->pointer_motion(9, 30, 30);
  h.c->pointer_button(9, BTN_LEFT, true);
  CHECK(SaysAfter(h, b, 0, "PRESS left page"), "the next page wasn't pressed");
  h.c->pointer_motion(7, 21, 21);
  h.c->pointer_button(7, BTN_LEFT, false);
  CHECK(SaysAfter(h, a, 0, "RELEASE left page"),
        "the first page never heard its release");
  CHECK(!Harness::Saw(b, {"RELEASE"}), "the next page heard it");
  // The next page is still pressed: it has the pointer past its edge too.
  h.c->pointer_motion(9, 300, 40);
  CHECK(SaysAfter(h, b, 0, "MOVE page 300,40") ||
            SaysAfter(h, b, 0, "ENTER page"),
        "nothing came");
  h.c->pointer_motion(9, 301, 41);
  CHECK(SaysAfter(h, b, 0, "MOVE page 301,41"),
        "the first page's release ended the next one's press");
  h.c->pointer_button(9, BTN_LEFT, false);
  CHECK(SaysAfter(h, b, 0, "RELEASE left page"),
        "the next page never heard its release");
  const size_t from = b->lines.size();
  h.c->pointer_motion(9, 302, 42);
  h.Pump(200);
  for (size_t i = from; i < b->lines.size(); i++)
    CHECK(b->lines[i].find("MOVE") == std::string::npos,
          "released, the page still has the pointer past its edge");
  return true;
}

bool a_press_holds_the_pointer_until_every_button_is_up() {
  // Mutation: any release ends the hold, whichever button it is for.
  Harness h;
  Proc* p = PointerPage(h, 7);
  CHECK(p, "the page wasn't shown");
  h.c->pointer_motion(7, 120, 120);
  h.c->pointer_button(7, BTN_LEFT, true);
  h.c->pointer_button(7, BTN_RIGHT, true);
  h.c->pointer_button(7, BTN_LEFT, false);
  CHECK(SaysAfter(h, p, 0, "RELEASE left popup"), "the popup wasn't clicked");
  h.c->pointer_motion(7, 20, 20);  // the page, but the popup is held
  h.c->pointer_leave(7);           // a held pointer isn't gone
  h.c->pointer_motion(7, 260, 20);
  CHECK(SaysAfter(h, p, 0, "MOVE popup 185,-55"),
        "the first release ended the hold");
  CHECK(!Harness::Saw(p, {"LEAVE"}), "the held popup was left");
  h.c->pointer_button(7, BTN_RIGHT, false);
  CHECK(SaysAfter(h, p, 0, "RELEASE right popup"), "no second release");
  CHECK(SaysAfter(h, p, 0, "LEAVE popup"), "the popup is held for good");
  return true;
}

bool a_popup_that_closes_under_a_press_leaves_the_page_its_release() {
  // Mutation: a release for a button that isn't held any more (its popup
  // closed) isn't passed on: the page under the pointer misses it.
  Harness h;
  Proc* p = PointerPage(h, 7);
  CHECK(p, "the page wasn't shown");
  h.c->pointer_motion(7, 120, 120);
  h.c->pointer_button(7, BTN_LEFT, true);
  CHECK(SaysAfter(h, p, 0, "PRESS left popup"), "the popup wasn't pressed");
  h.c->dismiss_popups(7);
  CHECK(SaysAfter(h, p, 0, "POPUP CLOSED"), "the popup didn't close");
  CHECK(SaysAfter(h, p, 0, "ENTER page"), "the page under it wasn't entered");
  h.c->pointer_motion(7, 121, 121);
  CHECK(SaysAfter(h, p, 0, "MOVE page 121,121"), "the page heard no move");
  h.c->pointer_button(7, BTN_LEFT, false);
  CHECK(SaysAfter(h, p, 0, "RELEASE left page"),
        "the page under the closed popup missed the release");
  // Nothing is held now: a click works, and past the edge is out.
  const size_t from = p->lines.size();
  h.Click(7, 30, 30);
  CHECK(SaysAfter(h, p, from, "PRESS left page"), "the page lost clicks");
  CHECK(SaysAfter(h, p, from, "RELEASE left page"), "the page lost a release");
  h.c->pointer_motion(7, 260, 20);
  CHECK(SaysAfter(h, p, from, "LEAVE page"), "the page is held");
  return true;
}

// A page as large as a maximised window on a 4K screen at 125%: GTK draws
// it at scale 2, 6144x3456 pixels a frame.
constexpr int kLargeW = 3072, kLargeH = 1728;

bool a_page_as_large_as_a_4k_screen_at_125_percent_is_shown() {
  // Mutation: a client's buffers are held to max_buffer_pixels whatever
  // size its page was given: the helper is dropped at its first large frame.
  Harness h;
  auto drawn = [&](int64_t area, int w, int hgt) {
    return h.WaitFor(
        [&] { return h.last_size[area] == std::make_pair(w, hgt); }, kStartMs);
  };
  h.c->set_size(7, kLargeW, kLargeH, 2);
  Proc* p = h.SpawnPages({{"7", ""}});
  CHECK(p && drawn(7, 2 * kLargeW, 2 * kLargeH),
        "no 6144x3456 frame (the client is %s)",
        p && h.Gone(p->client_id) ? "dropped" : "connected");
  // Shrunk, and grown again.
  h.c->set_size(7, 400, 300, 2);
  CHECK(drawn(7, 800, 600), "the page never shrank");
  h.c->set_size(7, kLargeW, kLargeH, 2);
  CHECK(drawn(7, 2 * kLargeW, 2 * kLargeH), "the page never grew again");
  // Back and forth, without waiting for its frames.
  for (int i = 0; i < 12; i++) {
    h.c->set_size(7, i % 2 ? 400 : kLargeW, i % 2 ? 300 : kLargeH, 2);
    h.Pump(40 * (i % 5));
  }
  CHECK(drawn(7, 800, 600), "the page's last size is %dx%d",
        h.last_size[7].first, h.last_size[7].second);
  CHECK(!h.Gone(p->client_id), "the client was dropped");
  return true;
}

bool a_large_page_follows_a_scale_another_page_was_given() {
  // Mutation: only the area given a new scale has its limit raised: there is
  // one output, so the other pages draw at that scale too, and the large
  // one's helper is dropped before the app gives it its own.
  Harness h;
  h.c->set_size(7, kLargeW, kLargeH, 1);
  Proc* p = h.SpawnPages({{"7", ""}});
  CHECK(p && h.WaitFor([&] { return h.frames[7] >= 2; }, kStartMs),
        "the page isn't drawing");
  h.c->set_size(9, 100, 100, 2);
  CHECK(h.WaitFor(
            [&] {
              return h.last_size[7] ==
                     std::make_pair(2 * kLargeW, 2 * kLargeH);
            },
            kStartMs),
        "no frame at the new scale (the client is %s)",
        h.Gone(p->client_id) ? "dropped" : "connected");
  // The app gives it its own, and the pages the old one back.
  h.c->set_size(7, kLargeW, kLargeH, 2);
  h.c->set_size(9, 100, 100, 1);
  h.c->set_size(7, kLargeW, kLargeH, 1);
  CHECK(h.WaitFor(
            [&] { return h.last_size[7] == std::make_pair(kLargeW, kLargeH); },
            kStartMs),
        "no frame at the old scale");
  CHECK(!h.Gone(p->client_id), "the client was dropped");
  return true;
}

bool a_buffer_drawn_for_the_size_before_doesnt_drop_the_client() {
  // Mutation: the limit follows the area's size of now alone: the helper is
  // dropped for the frame it had begun when its page shrank.
  Harness h;
  h.c->set_size(7, kLargeW, kLargeH, 2);
  Proc* p = h.Hostile("draw:6144x3456", 7);
  CHECK(p && h.WaitSaw(p, {"DRAWN"}), "the page wasn't shown");
  h.c->set_size(7, 400, 300, 1);
  CHECK(h.WaitSaw(p, {"LATE"}, 5000), "its late buffer dropped the client");
  h.Pump(100);
  CHECK(!h.Gone(p->client_id), "its late buffer dropped the client");
  return true;
}

bool a_client_that_draws_more_than_it_was_asked_for_is_dropped() {
  // Mutation: every client may send buffers up to the ceiling
  // (max_asked_buffer_pixels), whatever its pages were given.
  struct Case {
    const char* what;
    const char* mode;
    int w, h, scale;  // given to its area
    bool dropped;
  };
  const Case cases[] = {
      {"over the floor, in a small page", "draw:4100x4000", 400, 300, 1, true},
      {"under the floor, in a small page", "draw:4000x3900", 400, 300, 1,
       false},
      {"over its page's own limit", "draw:6656x3840", kLargeW, kLargeH, 2,
       true},
      {"another area's size", "draw:6144x3456", 400, 300, 2, true}};
  for (const Case& k : cases) {
    printf("TEST %s\n", k.what);
    Harness h;
    h.c->set_size(9, k.scale == 2 ? kLargeW : 10, kLargeH, 1);
    h.c->set_size(7, k.w, k.h, k.scale);
    Proc* p = h.Hostile(k.mode, 7);
    CHECK(p, "%s: no client", k.what);
    CHECK(h.WaitFor(
              [&] {
                return h.Gone(p->client_id) || Harness::Saw(p, {"DRAWN"});
              },
              kEventMs),
          "%s: the client did nothing", k.what);
    h.Pump(200);
    CHECK(h.Gone(p->client_id) == k.dropped, "%s: the client was %s", k.what,
          k.dropped ? "kept" : "dropped");
  }
  return true;
}

const Test kTests[] = {
    TEST(a_page_as_large_as_a_4k_screen_at_125_percent_is_shown),
    TEST(a_large_page_follows_a_scale_another_page_was_given),
    TEST(a_buffer_drawn_for_the_size_before_doesnt_drop_the_client),
    TEST(a_client_that_draws_more_than_it_was_asked_for_is_dropped),
    TEST(a_press_on_a_page_that_goes_doesnt_hold_the_next_one),
    TEST(a_release_for_one_page_leaves_the_press_on_another),
    TEST(a_press_holds_the_pointer_until_every_button_is_up),
    TEST(a_popup_that_closes_under_a_press_leaves_the_page_its_release),
    TEST(a_client_that_drags_anything_is_answered_and_goes_on),
    TEST(an_old_client_isnt_told_its_drag_was_cancelled),
    TEST(a_finger_scroll_leaves_nothing_to_the_next_one),
    TEST(a_drag_in_the_page_ends_and_the_page_goes_on),
    TEST(a_finger_scroll_is_no_wheel_and_ends_with_a_stop),
    TEST(small_finger_scrolls_add_up),
    TEST(a_diagonal_finger_scroll_moves_a_list_both_ways),
    TEST(a_finger_scroll_ends_with_the_page_it_was_on),
    TEST(a_finger_scroll_reaches_an_old_client_as_its_version_has_it),
    TEST(a_toplevel_gets_its_size_and_delivers_frames),
    TEST(two_toplevels_of_one_client_are_told_apart_by_area),
    TEST(a_toplevel_without_an_area_is_closed_and_never_reported),
    TEST(a_select_popup_stays_inside_the_area),
    TEST(the_wheel_scrolls_and_the_right_button_opens_the_context_menu),
    TEST(typing_reaches_the_focused_field),
    TEST(a_client_that_sends_garbage_is_dropped_and_the_compositor_goes_on),
    TEST(a_client_that_commits_without_waiting_is_paced_by_the_embedder),
    TEST(a_held_buffer_never_replaces_a_newer_frame),
    TEST(more_clients_than_the_limit_are_refused),
    TEST(
        a_client_that_exits_while_its_popup_has_the_keyboard_leaves_the_app_up),
    TEST(a_client_removed_while_its_popup_has_the_keyboard_leaves_the_app_up),
    TEST(a_page_is_shown_only_in_an_area_expected_for_its_client),
    TEST(copies_cost_pixels_not_stride),
    TEST(a_view_never_presented_is_copied_once),
    TEST(copies_are_capped_per_view_and_per_client),
    TEST(a_view_mapped_again_and_again_is_paced),
    TEST(cursor_copies_are_paced),
    TEST(a_client_that_died_under_the_pointer_is_destroyed_once),
    TEST(the_clipboard_goes_only_to_the_focused_page_and_only_into_a_pipe),
    TEST(a_dismiss_in_an_unfocused_area_gives_no_keys_or_clipboard),
    TEST(a_popup_made_again_on_the_same_surface_can_be_dismissed),
    TEST(a_popup_is_reported_inside_the_area_whatever_it_draws),
    TEST(a_page_made_again_and_again_is_paced),
    TEST(a_tall_narrow_buffer_is_charged_for_its_rows),
    TEST(a_page_binds_whatever_the_order_of_set_size_and_expect_area),
    TEST(a_page_repeats_keys_at_the_hosts_rate_with_the_hosts_locks),
    TEST(the_hosts_keyboard_leaves_nothing_on_a_queue_nobody_reads),
};

}  // namespace
}  // namespace octest

int main(int argc, char** argv) {
  using namespace octest;
  std::vector<Test> tests(std::begin(kTests), std::end(kTests));
  for (const Test& t : GpuTests())
    tests.push_back(t);
  for (const Test& t : RemoteTests())
    tests.push_back(t);
  setvbuf(stdout, nullptr, _IOLBF, 0);
  if (argc == 2 && strcmp(argv[1], "--list") == 0) {
    for (auto& t : tests)
      printf("%s\n", t.name);
    return 0;
  }
  // Set by tests/compositor/run.sh where NVIDIA's driver is loaded, whose
  // leaks it suppresses by library name.
  if (g_getenv("OC_TEST_KEEP_DRIVERS_LOADED"))
    KeepGpuDriversLoaded();
  int failed = 0, ran = 0;
  for (auto& t : tests) {
    bool wanted = argc == 1;
    for (int i = 1; i < argc; i++)
      if (strcmp(argv[i], t.name) == 0)
        wanted = true;
    if (!wanted)
      continue;
    ran++;
    g_failure.clear();
    printf("RUN  %s\n", t.name);
    bool ok = t.run();
    printf("%s %s%s%s\n", ok ? "PASS" : "FAIL", t.name, ok ? "" : ": ",
           g_failure.c_str());
    if (!ok)
      failed++;
  }
  if (ran == 0) {
    printf("no such test\n");
    return 2;
  }
  return failed ? 1 : 0;
}
