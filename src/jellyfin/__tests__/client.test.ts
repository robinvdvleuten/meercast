import {
  afterEach,
  beforeEach,
  describe,
  expect,
  it,
  jest,
} from "@jest/globals";
import type { AxiosRequestConfig } from "axios";
import MockAdapter from "axios-mock-adapter";
import type { BaseItemDto } from "@jellyfin/sdk/lib/generated-client/models/base-item-dto";
import type { PlaybackInfoResponse } from "@jellyfin/sdk/lib/generated-client/models/playback-info-response";

import {
  authenticateQuickConnect,
  clearAccessToken,
  createClient,
  createJellyfinApi,
  getPublicUsers,
  getServerInfo,
  normalizeServerUrl,
  pollQuickConnect,
  revokeAccessToken,
  startQuickConnect,
} from "../client";

jest.mock("expo-constants", () => ({
  __esModule: true,
  default: {
    expoConfig: {
      version: "1.2.3",
    },
  },
}));

const BASE_PATH = "https://jellyfin.example.test";

type ItemsResponse = { Items?: Partial<BaseItemDto>[] };

const EMPTY_ITEMS: ItemsResponse = { Items: [] };
const DEFAULT_ITEMS: ItemsResponse = {
  Items: [
    {
      Id: "item-1",
      ImageTags: { Primary: "primary-tag" },
      Name: "Tagged Feature",
      ParentBackdropImageTags: ["show-backdrop-tag"],
      ParentBackdropItemId: "show-1",
      RunTimeTicks: 13_800_000_000,
      SeriesId: "show-1",
      SeriesName: "Babar",
      Type: "Episode",
    },
  ],
};
const DEFAULT_PLAYBACK_INFO: PlaybackInfoResponse = {
  MediaSources: [
    {
      Id: "media-source-1",
      TranscodingUrl: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    },
  ],
  PlaySessionId: "play-session-1",
};

const api = createJellyfinApi(BASE_PATH, "test-device-id");
// Recreated per test so the client's session-scoped series cache is empty.
let client = createClient(api, "user-1");
const currentMedia = {
  backdropUri:
    "https://jellyfin.example.test/Items/show-1/Images/Backdrop?maxWidth=1920&quality=80&tag=show-backdrop-tag",
  itemId: "item-1",
  resumePositionSeconds: 0,
  runtimeLabel: "23 min",
  seriesId: "show-1",
  seriesName: "Babar",
  thumbnailUri:
    "https://jellyfin.example.test/Items/item-1/Images/Primary?maxWidth=640&quality=80&tag=primary-tag",
  title: "Tagged Feature",
};

type QueuedItemsResponse = ItemsResponse | { failStatus: number };

let itemsQueue: QueuedItemsResponse[] = [];
let episodesQueue: ItemsResponse[] = [];
let resumeQueue: ItemsResponse[] = [];
let playbackInfoQueue: PlaybackInfoResponse[] = [];
let quickConnectEnabled = true;
let sessionLogoutShouldFail = false;
let consoleLogSpy: jest.SpiedFunction<typeof console.log>;

const mock = new MockAdapter(api.axiosInstance, {
  onNoMatch: "throwException",
});

mock.onGet(/\/Items\?/).reply(() => {
  const next = itemsQueue.length ? itemsQueue.shift() : DEFAULT_ITEMS;

  return next && "failStatus" in next ? [next.failStatus, {}] : [200, next];
});
mock
  .onGet(/\/Shows\/[^/]+\/Episodes/)
  .reply(() => [
    200,
    episodesQueue.length ? episodesQueue.shift() : EMPTY_ITEMS,
  ]);
mock
  .onGet(/\/UserItems\/Resume/)
  .reply(() => [200, resumeQueue.length ? resumeQueue.shift() : EMPTY_ITEMS]);
mock
  .onPost(/\/Items\/[^/]+\/PlaybackInfo/)
  .reply(() => [
    200,
    playbackInfoQueue.length
      ? playbackInfoQueue.shift()
      : DEFAULT_PLAYBACK_INFO,
  ]);
mock.onPost(/\/Sessions\/Playing$/).reply(200, {});
mock.onPost(/\/Sessions\/Playing\/Progress$/).reply(200, {});
mock.onPost(/\/Sessions\/Playing\/Stopped$/).reply(200, {});
mock.onGet(/\/System\/Info\/Public$/).reply(200, {
  ServerName: "Home Jellyfin",
  Version: "10.11.10",
});
mock.onGet(/\/Users\/Public$/).reply(200, [
  { Id: "user-1", Name: "Alex", Policy: {} },
  { Id: "user-2", Name: "Sam", Policy: {} },
]);
mock.onGet(/\/QuickConnect\/Enabled$/).reply(() => [200, quickConnectEnabled]);
mock.onPost(/\/QuickConnect\/Initiate$/).reply(200, {
  Code: "ABC123",
  Secret: "secret-1",
});
mock.onGet(/\/QuickConnect\/Connect/).reply(200, {
  Authenticated: true,
  Secret: "secret-1",
});
mock.onPost(/\/Users\/AuthenticateWithQuickConnect$/).reply(200, {
  AccessToken: "access-token",
  User: { Id: "user-1", Name: "Alex" },
});
mock
  .onPost(/\/Sessions\/Logout$/)
  .reply(() => [sessionLogoutShouldFail ? 500 : 204, {}]);

function queueItems(data: ItemsResponse) {
  itemsQueue.push(data);
}

function queueItemsFailure(failStatus = 500) {
  itemsQueue.push({ failStatus });
}

function queueEpisodes(data: ItemsResponse) {
  episodesQueue.push(data);
}

function queueResume(data: ItemsResponse) {
  resumeQueue.push(data);
}

function queuePlaybackInfo(data: PlaybackInfoResponse) {
  playbackInfoQueue.push(data);
}

function pathnameOf(request: AxiosRequestConfig): string {
  return new URL(request.url ?? "", BASE_PATH).pathname;
}

function getParams(pathname: string): URLSearchParams {
  const url = mock.history.get.find((r) => pathnameOf(r) === pathname)?.url;

  if (!url) {
    throw new Error(`Expected a GET ${pathname} request.`);
  }

  return new URL(url, BASE_PATH).searchParams;
}

function getAllParams(pathname: string): URLSearchParams[] {
  return mock.history.get
    .filter((r) => pathnameOf(r) === pathname)
    .map((r) => new URL(r.url ?? "", BASE_PATH).searchParams);
}

function postBody(pathname: string): Record<string, unknown> {
  const request = mock.history.post.find((r) => pathnameOf(r) === pathname);

  if (!request) {
    throw new Error(`Expected a POST to ${pathname}.`);
  }

  return JSON.parse(request.data);
}

function playbackInfoCalled(): boolean {
  return mock.history.post.some((r) => pathnameOf(r).endsWith("/PlaybackInfo"));
}

function playbackInfoPost(): {
  body: Record<string, unknown>;
  params: URLSearchParams;
  pathname: string;
} {
  const request = mock.history.post.find((r) =>
    pathnameOf(r).endsWith("/PlaybackInfo"),
  );

  if (!request?.url) {
    throw new Error("Expected a PlaybackInfo POST.");
  }

  const url = new URL(request.url, BASE_PATH);

  return {
    body: JSON.parse(request.data),
    params: url.searchParams,
    pathname: url.pathname,
  };
}

beforeEach(() => {
  consoleLogSpy = jest
    .spyOn(console, "log")
    .mockImplementation(() => undefined);
  api.accessToken = "token";
  client = createClient(api, "user-1");
  itemsQueue = [];
  episodesQueue = [];
  resumeQueue = [];
  playbackInfoQueue = [];
  quickConnectEnabled = true;
  sessionLogoutShouldFail = false;
  mock.resetHistory();
});

afterEach(() => {
  consoleLogSpy.mockRestore();
});

describe("createJellyfinApi", () => {
  it("normalizes user-entered server URLs before creating an API instance", () => {
    const built = createJellyfinApi(
      "  http://192.0.2.10:8096///  ",
      "device-1",
    );

    expect(built.basePath).toBe("http://192.0.2.10:8096");
    expect(built.clientInfo).toEqual({
      name: "Meercast",
      version: "1.2.3",
    });
    expect(built.deviceInfo).toEqual({
      name: "Meercast",
      id: "device-1",
    });
  });

  it("rejects an empty server URL", () => {
    expect(() => normalizeServerUrl("   ")).toThrow(
      "Enter a Jellyfin server URL.",
    );
  });

  it("defaults a scheme-less host to https", () => {
    expect(normalizeServerUrl("jellyfin.local")).toBe("https://jellyfin.local");
  });

  it("defaults a scheme-less host with a port to https", () => {
    expect(normalizeServerUrl("jellyfin.local:8096")).toBe(
      "https://jellyfin.local:8096",
    );
  });

  it("keeps an explicit http scheme", () => {
    expect(normalizeServerUrl("http://192.0.2.10:8096/")).toBe(
      "http://192.0.2.10:8096",
    );
  });

  it("rejects non-http schemes", () => {
    expect(() => normalizeServerUrl("ftp://jellyfin.local")).toThrow(
      "The Jellyfin server URL must start with http:// or https://.",
    );
    expect(() => normalizeServerUrl("htp://jellyfin.local")).toThrow(
      "The Jellyfin server URL must start with http:// or https://.",
    );
  });

  it("rejects unparseable server URLs", () => {
    expect(() => normalizeServerUrl("http://exa mple.com")).toThrow(
      "Enter a valid Jellyfin server URL.",
    );
  });
});

it("fetches public system info for a provided API instance", async () => {
  await expect(getServerInfo(api)).resolves.toEqual({
    ServerName: "Home Jellyfin",
    Version: "10.11.10",
  });

  expect(
    mock.history.get.some((r) => pathnameOf(r) === "/System/Info/Public"),
  ).toBe(true);
});

it("fetches public users for a provided API instance", async () => {
  await expect(getPublicUsers(api)).resolves.toEqual([
    { Id: "user-1", Name: "Alex" },
    { Id: "user-2", Name: "Sam" },
  ]);

  expect(mock.history.get.some((r) => pathnameOf(r) === "/Users/Public")).toBe(
    true,
  );
});

it("starts Quick Connect when enabled", async () => {
  await expect(startQuickConnect(api)).resolves.toEqual({
    code: "ABC123",
    secret: "secret-1",
  });

  expect(
    mock.history.get.some((r) => pathnameOf(r) === "/QuickConnect/Enabled"),
  ).toBe(true);
  expect(
    mock.history.post.some((r) => pathnameOf(r) === "/QuickConnect/Initiate"),
  ).toBe(true);
});

it("rejects Quick Connect when the server has it disabled", async () => {
  quickConnectEnabled = false;

  await expect(startQuickConnect(api)).rejects.toThrow(
    "Quick Connect is not enabled on this server.",
  );
  expect(
    mock.history.post.some((r) => pathnameOf(r) === "/QuickConnect/Initiate"),
  ).toBe(false);
});

it("polls Quick Connect state with the secret request shape", async () => {
  await expect(pollQuickConnect(api, "secret-1")).resolves.toEqual({
    Authenticated: true,
    Secret: "secret-1",
  });

  expect(getParams("/QuickConnect/Connect").get("secret")).toBe("secret-1");
});

it("authenticates with Quick Connect using the secret request shape", async () => {
  await expect(authenticateQuickConnect(api, "secret-1")).resolves.toEqual({
    AccessToken: "access-token",
    User: { Id: "user-1", Name: "Alex" },
  });

  expect(postBody("/Users/AuthenticateWithQuickConnect")).toEqual({
    Secret: "secret-1",
  });
});

it("clears memory-only access token state", () => {
  clearAccessToken(api);

  expect(api.accessToken).toBe("");
});

function logoutRequests(): AxiosRequestConfig[] {
  return mock.history.post.filter(
    (request) => pathnameOf(request) === "/Sessions/Logout",
  );
}

it("revokes an access token server-side and clears it locally", async () => {
  await revokeAccessToken(api, "revoked-token");

  const [request] = logoutRequests();

  expect(request).toBeDefined();
  expect(String(request.headers?.Authorization)).toContain(
    'Token="revoked-token"',
  );
  expect(api.accessToken).toBe("");
});

it("skips server revocation when there is no token to revoke", async () => {
  await revokeAccessToken(api, null);

  expect(logoutRequests()).toHaveLength(0);
  expect(api.accessToken).toBe("");
});

it("clears the token locally even when revocation fails", async () => {
  const consoleWarnSpy = jest
    .spyOn(console, "warn")
    .mockImplementation(() => undefined);

  sessionLogoutShouldFail = true;

  await expect(
    revokeAccessToken(api, "revoked-token"),
  ).resolves.toBeUndefined();
  expect(api.accessToken).toBe("");
  expect(consoleWarnSpy).toHaveBeenCalledWith(
    "[meercast]",
    "jellyfin.session_revoke_failed",
    expect.anything(),
  );

  consoleWarnSpy.mockRestore();
});

it("resolves the ranked next meercast-tagged playback source", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        Name: "Tagged Feature",
        SeriesId: "show-1",
        Type: "Episode",
      },
      {
        Id: "item-2",
        Name: "Same Show Feature",
        SeriesId: "show-1",
        Type: "Episode",
        UserData: { PlayCount: 0 },
      },
      {
        Id: "item-3",
        ImageTags: { Primary: "ranked-primary-tag" },
        Name: "Ranked Feature",
        SeriesId: "show-2",
        Type: "Episode",
        UserData: {
          LastPlayedDate: "2026-01-01T12:00:00.000Z",
          PlayCount: 4,
        },
      },
    ],
  });

  await expect(
    client.getRankedNextPlaybackSource({
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-3",
      title: "Ranked Feature",
    }),
  );

  const params = getParams("/Items");

  expect(params.get("fields")?.split(",")).toContain("Tags");
  expect(params.get("enableUserData")).toBe("true");
  // The tagged queue page is a random server-side sample of the library.
  expect(params.getAll("sortBy")).toEqual(["Random"]);
  expect(params.has("sortOrder")).toBe(false);
  expect(params.get("limit")).toBe("100");

  const playbackInfo = playbackInfoPost();

  expect(playbackInfo.pathname).toBe("/Items/item-3/PlaybackInfo");
  expect(playbackInfo.params.get("userId")).toBe("user-1");
  expect(playbackInfo.params.get("enableTranscoding")).toBe("true");
  expect(playbackInfo.params.get("allowAudioStreamCopy")).toBe("true");
  expect(playbackInfo.params.get("allowVideoStreamCopy")).toBe("true");
  expect(playbackInfo.params.get("enableDirectPlay")).toBe("true");
  expect(playbackInfo.params.get("enableDirectStream")).toBe("true");
  expect(playbackInfo.body).toEqual(
    expect.objectContaining({
      AllowAudioStreamCopy: true,
      AllowVideoStreamCopy: true,
      DeviceProfile: expect.objectContaining({
        DirectPlayProfiles: [
          expect.objectContaining({
            AudioCodec: "aac,mp3,ac3,eac3",
            Container: "mp4,m4v,mov",
            Type: "Video",
            VideoCodec: "h264,hevc",
          }),
        ],
        SubtitleProfiles: [
          expect.objectContaining({
            Format: "vtt",
            Method: "External",
          }),
          expect.objectContaining({
            Format: "vtt",
            Method: "Hls",
          }),
        ],
        TranscodingProfiles: [
          expect.objectContaining({
            AudioCodec: "aac,mp3,ac3,eac3",
            Container: "ts",
            EnableSubtitlesInManifest: true,
            Protocol: "hls",
            Type: "Video",
            VideoCodec: "h264",
          }),
        ],
      }),
      EnableDirectPlay: true,
      EnableDirectStream: true,
      EnableTranscoding: true,
      UserId: "user-1",
    }),
  );
});

it("maps tagged queue candidate play history fields", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        Name: "Tagged Feature",
        SeriesId: "show-1",
        Type: "Episode",
      },
      {
        Id: "item-2",
        Name: "Never Played",
        SeriesId: "show-2",
        Type: "Episode",
        UserData: { PlayCount: 0 },
      },
      {
        Id: "item-3",
        Name: "Played Before",
        SeriesId: "show-3",
        Type: "Episode",
        UserData: {
          LastPlayedDate: "2026-01-01T12:00:00.000Z",
          PlayCount: 1,
        },
      },
    ],
  });

  await expect(
    client.getRankedNextPlaybackSource({
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("maps tagged queue sequence metadata for ranked candidates", async () => {
  queueItems({
    Items: [
      {
        Id: "plain-tagged",
        Name: "Plain Tagged",
        Tags: ["meercast"],
        Type: "Movie",
      },
      {
        Id: "episode-i",
        Name: "Episode I",
        PremiereDate: "1999-05-19T00:00:00.000Z",
        Tags: ["meercast", "starwars"],
        Type: "Movie",
      },
      {
        Id: "episode-iv",
        Name: "Episode IV",
        PremiereDate: "1977-05-25T00:00:00.000Z",
        Tags: ["meercast", "starwars"],
        Type: "Movie",
      },
    ],
  });

  await expect(client.getRankedQueue({})).resolves.toEqual([
    expect.objectContaining({ id: "plain-tagged" }),
    expect.objectContaining({ id: "episode-iv" }),
    expect.objectContaining({ id: "episode-i" }),
  ]);
});

it("maps episode index metadata for same-sequence series ordering", async () => {
  queueItems({
    Items: [
      {
        Id: "episode-2",
        IndexNumber: 2,
        Name: "Episode 2",
        ParentIndexNumber: 1,
        PremiereDate: "2026-01-08T00:00:00.000Z",
        SeriesId: "show-1",
        Tags: ["meercast", "shared-series"],
        Type: "Episode",
      },
      {
        Id: "episode-1",
        IndexNumber: 1,
        Name: "Episode 1",
        ParentIndexNumber: 1,
        PremiereDate: "2026-01-01T00:00:00.000Z",
        SeriesId: "show-1",
        Tags: ["meercast", "shared-series"],
        Type: "Episode",
      },
    ],
  });

  await expect(client.getRankedQueue({})).resolves.toEqual([
    expect.objectContaining({ id: "episode-1" }),
    expect.objectContaining({ id: "episode-2" }),
  ]);
});

it("resolves the ranked current playback source", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        Name: "Previous Show",
        SeriesId: "show-previous",
        Type: "Episode",
      },
      {
        Id: "item-2",
        Name: "Different Show",
        SeriesId: "show-2",
        Type: "Episode",
      },
    ],
  });

  await expect(
    client.getRankedCurrentPlaybackSource({
      recentSeriesIds: ["show-previous"],
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("prefers unfinished tagged queue candidates", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        Name: "Tagged Feature",
        SeriesId: "show-1",
        Type: "Episode",
      },
      {
        Id: "item-2",
        Name: "Never Played",
        SeriesId: "show-2",
        Type: "Episode",
        UserData: { PlayCount: 0 },
      },
      {
        Id: "item-3",
        Name: "Unfinished",
        SeriesId: "show-1",
        Type: "Episode",
        UserData: {
          PlaybackPositionTicks: 120_000_000,
          PlayCount: 1,
        },
      },
    ],
  });

  await expect(
    client.getRankedNextPlaybackSource({
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-3" }));
});

it("excludes the active tagged item from ranked candidates", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        Name: "Tagged Feature",
        SeriesId: "show-1",
        Type: "Episode",
      },
      {
        Id: "item-2",
        Name: "Next Feature",
        SeriesId: "show-2",
        Type: "Episode",
      },
    ],
  });

  await expect(
    client.getRankedNextPlaybackSource({
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("excludes additional ranked next items and series when requested", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        Name: "Current Feature",
        SeriesId: "show-1",
        Type: "Episode",
      },
      {
        Id: "item-2",
        Name: "Skipped Feature",
        SeriesId: "show-2",
        Type: "Episode",
      },
      {
        Id: "item-3",
        Name: "Same Series Feature",
        SeriesId: "show-1",
        Type: "Episode",
      },
      {
        Id: "item-4",
        Name: "Fresh Feature",
        SeriesId: "show-4",
        Type: "Episode",
      },
    ],
  });

  await expect(
    client.getRankedNextMedia(
      {
        itemId: "item-1",
        seriesId: "show-1",
      },
      {
        excludeItemIds: ["item-2"],
        excludeSeriesIds: ["show-1"],
      },
    ),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-4" }));
});

it("demotes recently completed items in ranked next candidates", async () => {
  queueItems({
    Items: [
      { Id: "item-2", Name: "Just Watched Movie", Type: "Movie" },
      { Id: "item-3", Name: "Fresh Movie", Type: "Movie" },
    ],
  });

  await expect(
    client.getRankedNextMedia(
      { itemId: "item-1", seriesId: null },
      { recentItemIds: ["item-2"] },
    ),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-3" }));
});

it("still excludes the current item when it is also in the recent history", async () => {
  queueItems({
    Items: [
      { Id: "item-1", Name: "Current Movie", Type: "Movie" },
      { Id: "item-2", Name: "Recently Watched Movie", Type: "Movie" },
    ],
  });

  // item-1 is excluded outright (current), item-2 is only soft-demoted, so
  // it still plays rather than dead-ending the queue.
  await expect(
    client.getRankedNextMedia(
      { itemId: "item-1", seriesId: null },
      { recentItemIds: ["item-1", "item-2"] },
    ),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("demotes recently completed items in the ranked startup fallback", async () => {
  queueItems({
    Items: [
      { Id: "item-1", Name: "Just Watched Movie", Type: "Movie" },
      { Id: "item-2", Name: "Fresh Movie", Type: "Movie" },
    ],
  });

  await expect(
    client.getStartupMedia({ recentItemIds: ["item-1"] }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("resolves a ranked series candidate to that series' next playable episode", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        IndexNumber: 1,
        Name: "Episode 1",
        SeriesId: "show-progress",
        SeriesName: "Progress Show",
        Type: "Episode",
        UserData: {
          LastPlayedDate: "2026-01-01T12:00:00.000Z",
          PlayCount: 1,
        },
      },
    ],
  });
  queueEpisodes({
    Items: [
      {
        Id: "item-1",
        IndexNumber: 1,
        Name: "Episode 1",
        SeriesId: "show-progress",
        SeriesName: "Progress Show",
        Type: "Episode",
        UserData: {
          LastPlayedDate: "2026-01-01T12:00:00.000Z",
          PlayCount: 1,
        },
      },
      {
        Id: "item-13",
        IndexNumber: 13,
        Name: "Episode 13",
        SeriesId: "show-progress",
        SeriesName: "Progress Show",
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 180_000_000 },
      },
    ],
  });

  await expect(
    client.getRankedNextMedia({
      itemId: "current-item",
      seriesId: "show-current",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-13",
      resumePositionSeconds: 18,
      title: "Episode 13",
    }),
  );

  const episodesRequest = mock.history.get.find(
    (request) => pathnameOf(request) === "/Shows/show-progress/Episodes",
  );

  expect(episodesRequest?.url).toBeDefined();

  const episodesParams = new URL(episodesRequest?.url ?? "", BASE_PATH)
    .searchParams;

  expect(episodesParams.get("seriesId")).toBeNull();
  expect(episodesParams.get("enableUserData")).toBe("true");
  expect(episodesParams.get("fields")?.split(",")).toContain("Tags");
});

it("resolves an in-progress series to the first unplayed episode after progress", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        IndexNumber: 1,
        Name: "Episode 1",
        SeriesId: "show-progress",
        SeriesName: "Progress Show",
        Type: "Episode",
        UserData: {
          Played: true,
          PlayCount: 1,
        },
      },
    ],
  });
  queueEpisodes({
    Items: [
      {
        Id: "item-1",
        IndexNumber: 1,
        Name: "Episode 1",
        ParentIndexNumber: 1,
        SeriesId: "show-progress",
        SeriesName: "Progress Show",
        Type: "Episode",
        UserData: {
          Played: true,
          PlayCount: 1,
        },
      },
      {
        Id: "item-13",
        IndexNumber: 13,
        Name: "Episode 13",
        ParentIndexNumber: 1,
        SeriesId: "show-progress",
        SeriesName: "Progress Show",
        Type: "Episode",
        UserData: {
          Played: true,
          PlayCount: 1,
        },
      },
      {
        Id: "item-14",
        IndexNumber: 14,
        Name: "Episode 14",
        ParentIndexNumber: 1,
        SeriesId: "show-progress",
        SeriesName: "Progress Show",
        Type: "Episode",
      },
    ],
  });

  await expect(
    client.getRankedNextMedia({
      itemId: "current-item",
      seriesId: "show-current",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-14",
      title: "Episode 14",
    }),
  );
});

function progressShowEpisode(
  indexNumber: number,
  userData?: Partial<BaseItemDto>["UserData"],
): Partial<BaseItemDto> {
  return {
    Id: `item-${indexNumber}`,
    IndexNumber: indexNumber,
    Name: `Episode ${indexNumber}`,
    ParentIndexNumber: 1,
    SeriesId: "show-progress",
    SeriesName: "Progress Show",
    Type: "Episode",
    UserData: userData,
  };
}

it("does not treat a started-but-unplayed episode as series progress", async () => {
  // Jellyfin bumps PlayCount/LastPlayedDate on playback start; an episode
  // abandoned early ends up with position 0 and Played false but PlayCount 1.
  const startedOnly = {
    LastPlayedDate: "2026-01-01T12:00:00.000Z",
    PlayCount: 1,
    Played: false,
  };

  queueItems({ Items: [progressShowEpisode(2)] });
  queueEpisodes({
    Items: [
      progressShowEpisode(1, startedOnly),
      progressShowEpisode(2),
      progressShowEpisode(3, startedOnly),
    ],
  });

  await expect(
    client.getRankedNextMedia({
      itemId: "current-item",
      seriesId: "show-current",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-1" }));
});

it("resumes a fresh series after the last played episode, ignoring later started-only episodes", async () => {
  queueItems({ Items: [progressShowEpisode(3)] });
  queueEpisodes({
    Items: [
      progressShowEpisode(1, { PlayCount: 1, Played: true }),
      progressShowEpisode(2),
      progressShowEpisode(3, { PlayCount: 1, Played: false }),
    ],
  });

  await expect(
    client.getRankedNextMedia({
      itemId: "current-item",
      seriesId: "show-current",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("never resolves the next media to the currently playing episode", async () => {
  // While item-2 plays (resumed, so it is the series' partially watched
  // episode), a same-series queue candidate must resolve past it.
  queueItems({ Items: [progressShowEpisode(3)] });
  queueEpisodes({
    Items: [
      progressShowEpisode(1, { Played: true }),
      progressShowEpisode(2, { PlaybackPositionTicks: 180_000_000 }),
      progressShowEpisode(3),
      progressShowEpisode(4),
    ],
  });

  await expect(
    client.getRankedNextMedia({ itemId: "item-2", seriesId: "show-progress" }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-3" }));
});

it("skips a series whose remaining episodes are all excluded", async () => {
  queueItems({
    Items: [
      progressShowEpisode(2),
      { Id: "movie-1", Name: "Other Feature", Type: "Movie" },
    ],
  });
  queueEpisodes({
    Items: [
      progressShowEpisode(1, { PlaybackPositionTicks: 180_000_000 }),
      progressShowEpisode(2),
    ],
  });

  await expect(
    client.getRankedNextMedia(
      { itemId: "item-1", seriesId: "show-progress" },
      { excludeItemIds: ["item-2"] },
    ),
  ).resolves.toEqual(expect.objectContaining({ itemId: "movie-1" }));
});

it("caches series episode pages per client and invalidates on playback stop", async () => {
  const rankedQueuePage: ItemsResponse = {
    Items: [
      {
        Id: "item-1",
        Name: "Episode 1",
        SeriesId: "show-progress",
        SeriesName: "Progress Show",
        Type: "Episode",
      },
    ],
  };

  queueItems(rankedQueuePage);
  queueItems(rankedQueuePage);
  queueItems(rankedQueuePage);

  function countEpisodesRequests() {
    return mock.history.get.filter(
      (request) => pathnameOf(request) === "/Shows/show-progress/Episodes",
    ).length;
  }

  await client.getRankedNextMedia({ itemId: "other", seriesId: "other-show" });
  await client.getRankedNextMedia({ itemId: "other", seriesId: "other-show" });

  expect(countEpisodesRequests()).toBe(1);

  await client.reportPlaybackStopped(
    {
      ...defaultPlaybackSourceForSeries("show-progress"),
    },
    42,
  );
  await client.getRankedNextMedia({ itemId: "other", seriesId: "other-show" });

  expect(countEpisodesRequests()).toBe(2);
});

function defaultPlaybackSourceForSeries(seriesId: string) {
  return {
    ...currentMedia,
    audioTracks: [],
    contentType: "hls" as const,
    mediaSourceId: "media-source-1",
    playMethod: "Transcode" as const,
    playSessionId: "play-session-1",
    seriesId,
    subtitleTracks: [],
    uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
  };
}

it("ranks next candidates even when the current item is not in the queue page", async () => {
  queueItems({
    Items: [{ Id: "item-2", Name: "Next Feature", Type: "Episode" }],
  });

  await expect(
    client.getRankedNextPlaybackSource({
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("returns null when no ranked tagged candidate is available", async () => {
  queueItems({
    Items: [{ Id: "item-1", Name: "Tagged Feature", Type: "Episode" }],
  });

  await expect(
    client.getRankedNextPlaybackSource({
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toBeNull();
});

it("rejects ranked current lookup when no tagged candidate is available", async () => {
  queueItems({ Items: [] });

  await expect(client.getRankedCurrentMedia()).rejects.toThrow(
    "No meercast video found.",
  );
});

it("resolves lightweight ranked current metadata without playback negotiation", async () => {
  await expect(client.getRankedCurrentMedia()).resolves.toEqual(currentMedia);

  expect(playbackInfoCalled()).toBe(false);
});

it("uses the first partially watched tagged resume item for startup", async () => {
  queueResume({
    Items: [
      {
        Id: "not-tagged",
        Name: "Not Tagged",
        Tags: ["other"],
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 120_000_000 },
      },
      {
        Id: "item-2",
        Name: "Resume Feature",
        SeriesId: "show-2",
        SeriesName: "Resume Show",
        Tags: ["meercast"],
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 180_000_000 },
      },
    ],
  });

  await expect(client.getStartupMedia()).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-2",
      resumePositionSeconds: 18,
      title: "Resume Feature",
    }),
  );

  const params = getParams("/UserItems/Resume");

  expect(params.get("fields")?.split(",")).toContain("Tags");
  expect(params.get("enableUserData")).toBe("true");
  // Tagged eligibility filters client-side, so the resume page must be
  // large enough that tagged resumable items are not silently truncated.
  expect(params.get("limit")).toBe("100");
  // Resume must never be randomized: only the tagged queue page samples
  // randomly; Continue Watching keeps the server's resume ordering.
  expect(params.has("sortBy")).toBe(false);
  expect(params.has("sortOrder")).toBe(false);
});

it("uses a partially watched resume item from a tagged series", async () => {
  queueResume({
    Items: [
      {
        Id: "item-2",
        Name: "Resume Feature",
        SeriesId: "show-2",
        SeriesName: "Resume Show",
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 180_000_000 },
      },
    ],
  });
  queueItems({
    Items: [
      {
        Id: "show-2",
        Name: "Resume Show",
        Tags: ["meercast"],
        Type: "Series",
      },
    ],
  });

  await expect(client.getStartupMedia()).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-2",
      resumePositionSeconds: 18,
      title: "Resume Feature",
    }),
  );

  const seriesParams = getParams("/Items");

  expect(seriesParams.get("ids")).toBe("show-2");
  expect(seriesParams.get("tags")).toBe("meercast");
  expect(seriesParams.get("includeItemTypes")).toBe("Series");
  expect(seriesParams.get("fields")?.split(",")).toContain("Tags");
});

it("uses a directly tagged resume item without a series lookup", async () => {
  queueResume({
    Items: [
      {
        Id: "item-2",
        Name: "Resume Feature",
        SeriesId: "show-2",
        SeriesName: "Resume Show",
        Tags: ["meercast"],
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 180_000_000 },
      },
    ],
  });

  await expect(client.getStartupMedia()).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-2",
      resumePositionSeconds: 18,
      title: "Resume Feature",
    }),
  );

  expect(mock.history.get.map(pathnameOf)).toEqual(["/UserItems/Resume"]);
});

it("falls back to ranked startup when resumable item series is not tagged", async () => {
  queueResume({
    Items: [
      {
        Id: "item-2",
        Name: "Resume Feature",
        SeriesId: "show-2",
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 180_000_000 },
      },
    ],
  });
  queueItems({ Items: [] });
  queueItems({
    Items: [
      {
        Id: "item-ranked",
        Name: "Ranked Current",
        Tags: ["meercast"],
        Type: "Episode",
      },
    ],
  });

  await expect(client.getStartupMedia()).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-ranked",
      resumePositionSeconds: 0,
      title: "Ranked Current",
    }),
  );

  const [seriesParams, rankedParams] = getAllParams("/Items");

  expect(seriesParams.get("ids")).toBe("show-2");
  expect(seriesParams.get("includeItemTypes")).toBe("Series");
  expect(rankedParams.get("tags")).toBe("meercast");
  expect(rankedParams.getAll("includeItemTypes")).toContain("Episode");
});

it("ignores resume items without a partial playback position", async () => {
  queueResume({
    Items: [
      {
        Id: "item-2",
        Name: "Zero Position Resume",
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 0 },
      },
    ],
  });
  queueItems({
    Items: [
      {
        Id: "item-1",
        Name: "Ranked Fallback",
        Tags: ["meercast"],
        Type: "Episode",
      },
    ],
  });

  await expect(client.getStartupMedia()).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-1",
      resumePositionSeconds: 0,
      title: "Ranked Fallback",
    }),
  );
});

it("uses a validated last active item only when still tagged and partially watched", async () => {
  queueItems({
    Items: [
      {
        Id: "item-active",
        Name: "Last Active",
        SeriesId: "show-active",
        Tags: ["meercast"],
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 120_000_000 },
      },
    ],
  });

  await expect(
    client.getStartupMedia({
      lastActiveItemId: "item-active",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-active",
      resumePositionSeconds: 12,
      title: "Last Active",
    }),
  );

  const params = getParams("/Items");

  expect(params.get("ids")).toBe("item-active");
  expect(params.has("tags")).toBe(false);
  expect(params.get("userId")).toBe("user-1");
});

it("uses a validated last active item from a tagged series", async () => {
  queueItems({
    Items: [
      {
        Id: "item-active",
        Name: "Last Active",
        SeriesId: "show-active",
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 120_000_000 },
      },
    ],
  });
  // The ranked queue page is prefetched in parallel with the item lookup.
  queueItems({ Items: [] });
  queueItems({
    Items: [
      {
        Id: "show-active",
        Name: "Active Show",
        Tags: ["meercast"],
        Type: "Series",
      },
    ],
  });

  await expect(
    client.getStartupMedia({
      lastActiveItemId: "item-active",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-active",
      resumePositionSeconds: 12,
      title: "Last Active",
    }),
  );

  const [itemParams, queuePageParams, seriesParams] = getAllParams("/Items");

  expect(itemParams.get("ids")).toBe("item-active");
  expect(itemParams.has("tags")).toBe(false);
  expect(queuePageParams.get("tags")).toBe("meercast");
  expect(seriesParams.get("ids")).toBe("show-active");
  expect(seriesParams.get("tags")).toBe("meercast");
  expect(seriesParams.get("includeItemTypes")).toBe("Series");
  expect(seriesParams.get("fields")?.split(",")).toContain("Tags");
});

it("uses a validated last active item even when the queue page prefetch fails", async () => {
  queueItems({
    Items: [
      {
        Id: "item-active",
        Name: "Last Active",
        Tags: ["meercast"],
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 120_000_000 },
      },
    ],
  });
  // The ranked queue page prefetch fires in parallel but is only awaited on
  // the fallback path; its failure must not reject an accepted hint.
  queueItemsFailure();

  await expect(
    client.getStartupMedia({
      lastActiveItemId: "item-active",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-active",
      title: "Last Active",
    }),
  );
});

it("falls back to ranked current when the last active hint is not resumable", async () => {
  queueItems({
    Items: [
      {
        Id: "item-active",
        Name: "Last Active",
        Type: "Episode",
        UserData: { PlaybackPositionTicks: 0 },
      },
    ],
  });
  queueItems({
    Items: [
      {
        Id: "item-ranked",
        Name: "Ranked Current",
        Type: "Episode",
      },
    ],
  });

  await expect(
    client.getStartupMedia({
      lastActiveItemId: "item-active",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-ranked",
      title: "Ranked Current",
    }),
  );
});

it("resolves lightweight ranked next metadata without playback negotiation", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        Name: "Tagged Feature",
        SeriesId: "show-1",
        Type: "Episode",
      },
      {
        Id: "item-2",
        Name: "Next Feature",
        SeriesId: "show-2",
        Type: "Episode",
      },
    ],
  });

  await expect(
    client.getRankedNextMedia({
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-2",
      title: "Next Feature",
    }),
  );
  expect(playbackInfoCalled()).toBe(false);
});

it("prefers direct play for compatible static video sources", async () => {
  queuePlaybackInfo({
    MediaSources: [
      {
        Container: "mp4",
        Id: "media-source-1",
        RequiredHttpHeaders: {
          "X-Media-Source": "direct",
        },
        SupportsDirectPlay: true,
        SupportsDirectStream: true,
        TranscodingUrl: "/videos/item-1/master.m3u8",
      },
    ],
    PlaySessionId: "play-session-1",
  });

  const source = await client.getPlaybackSource(currentMedia);
  const uri = new URL(source.uri);

  expect(source).toEqual({
    ...currentMedia,
    audioTracks: [],
    contentType: "progressive",
    headers: expect.objectContaining({
      Authorization: expect.stringContaining('Token="token"'),
      "X-Media-Source": "direct",
    }),
    mediaSourceId: "media-source-1",
    playMethod: "DirectPlay",
    playSessionId: "play-session-1",
    subtitleTracks: [],
    uri: source.uri,
  });
  expect(uri.pathname).toBe("/Videos/item-1/stream.mp4");
  expect(uri.searchParams.get("static")).toBe("true");
  expect(uri.searchParams.get("mediaSourceId")).toBe("media-source-1");
  expect(uri.searchParams.get("playSessionId")).toBe("play-session-1");
  expect(uri.searchParams.get("deviceId")).toBe("test-device-id");
  expect(uri.searchParams.has("api_key")).toBe(false);
  expect(uri.searchParams.has("token")).toBe(false);
});

it("uses direct stream when direct play is not available", async () => {
  queuePlaybackInfo({
    MediaSources: [
      {
        Container: "mkv",
        Id: "media-source-1",
        SupportsDirectPlay: false,
        SupportsDirectStream: true,
      },
    ],
    PlaySessionId: "play-session-1",
  });

  const source = await client.getPlaybackSource(currentMedia);
  const uri = new URL(source.uri);

  expect(source).toEqual(
    expect.objectContaining({
      contentType: "progressive",
      mediaSourceId: "media-source-1",
      playMethod: "DirectStream",
      playSessionId: "play-session-1",
    }),
  );
  expect(source.headers).toEqual(
    expect.objectContaining({
      Authorization: expect.stringContaining('Token="token"'),
    }),
  );
  expect(uri.pathname).toBe("/Videos/item-1/stream.mp4");
  expect(uri.searchParams.get("enableAutoStreamCopy")).toBe("true");
  expect(uri.searchParams.get("allowAudioStreamCopy")).toBe("true");
  expect(uri.searchParams.get("allowVideoStreamCopy")).toBe("true");
  expect(uri.searchParams.get("mediaSourceId")).toBe("media-source-1");
  expect(uri.searchParams.get("playSessionId")).toBe("play-session-1");
  expect(uri.searchParams.get("deviceId")).toBe("test-device-id");
  expect(uri.searchParams.has("api_key")).toBe(false);
  expect(uri.searchParams.has("token")).toBe(false);
});

it("maps playback media stream audio and subtitle metadata", async () => {
  queuePlaybackInfo({
    MediaSources: [
      {
        Id: "media-source-1",
        MediaStreams: [
          {
            DisplayTitle: "English - Dolby Digital",
            Index: 1,
            IsDefault: true,
            Language: "eng",
            Type: "Audio",
          },
          {
            DisplayTitle: "Nederlands",
            Index: 2,
            IsDefault: false,
            Language: "nld",
            Type: "Audio",
          },
          {
            DeliveryMethod: "External",
            DisplayTitle: "English SDH",
            Index: 3,
            IsDefault: true,
            IsExternal: true,
            IsForced: false,
            Language: "eng",
            Type: "Subtitle",
          },
          {
            DeliveryMethod: "Hls",
            DisplayTitle: "Signs and Songs",
            Index: 4,
            IsForced: true,
            Language: "eng",
            Type: "Subtitle",
          },
          {
            DisplayTitle: "Video",
            Index: 0,
            Type: "Video",
          },
        ],
        TranscodingUrl: "/videos/item-1/master.m3u8",
      },
    ],
    PlaySessionId: "play-session-1",
  });

  await expect(client.getPlaybackSource(currentMedia)).resolves.toEqual(
    expect.objectContaining({
      audioTracks: [
        {
          displayTitle: "English - Dolby Digital",
          index: 1,
          isDefault: true,
          language: "eng",
        },
        {
          displayTitle: "Nederlands",
          index: 2,
          isDefault: false,
          language: "nld",
        },
      ],
      subtitleTracks: [
        {
          deliveryMethod: "External",
          displayTitle: "English SDH",
          index: 3,
          isDefault: true,
          isExternal: true,
          isForced: false,
          language: "eng",
        },
        {
          deliveryMethod: "Hls",
          displayTitle: "Signs and Songs",
          index: 4,
          isDefault: false,
          isExternal: false,
          isForced: true,
          language: "eng",
        },
      ],
    }),
  );
});

it("falls back to transcoding for playback", async () => {
  await expect(client.getPlaybackSource(currentMedia)).resolves.toEqual({
    ...currentMedia,
    audioTracks: [],
    contentType: "hls",
    mediaSourceId: "media-source-1",
    playMethod: "Transcode",
    playSessionId: "play-session-1",
    subtitleTracks: [],
    uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
  });

  const playbackInfo = playbackInfoPost();

  expect(playbackInfo.pathname).toBe("/Items/item-1/PlaybackInfo");
  expect(playbackInfo.params.get("userId")).toBe("user-1");
  expect(playbackInfo.params.get("enableDirectPlay")).toBe("true");
  expect(playbackInfo.params.get("enableDirectStream")).toBe("true");
  expect(playbackInfo.params.get("enableTranscoding")).toBe("true");
  expect(playbackInfo.body).toEqual(
    expect.objectContaining({
      DeviceProfile: expect.objectContaining({
        Name: "Meercast AVPlayer",
        DirectPlayProfiles: [
          expect.objectContaining({
            Container: "mp4,m4v,mov",
          }),
        ],
        SubtitleProfiles: [
          expect.objectContaining({
            Format: "vtt",
            Method: "External",
          }),
          expect.objectContaining({
            Format: "vtt",
            Method: "Hls",
          }),
        ],
        TranscodingProfiles: [
          expect.objectContaining({
            Container: "ts",
            EnableSubtitlesInManifest: true,
            Protocol: "hls",
          }),
        ],
      }),
      UserId: "user-1",
    }),
  );
});

it("resolves relative Jellyfin transcoding URLs against the server URL", async () => {
  queuePlaybackInfo({
    MediaSources: [
      {
        Id: "media-source-1",
        TranscodingUrl: "/videos/item-1/master.m3u8",
      },
    ],
    PlaySessionId: "play-session-1",
  });

  await expect(client.getPlaybackSource(currentMedia)).resolves.toEqual(
    expect.objectContaining({
      contentType: "hls",
      playMethod: "Transcode",
      uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    }),
  );
});

it("requests server-side resized thumbnail and backdrop images", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        ImageTags: { Primary: "primary-tag" },
        Name: "Sized Feature",
        ParentBackdropImageTags: ["show-backdrop-tag"],
        ParentBackdropItemId: "show-1",
        Type: "Episode",
      },
    ],
  });

  const media = await client.getRankedCurrentMedia();
  const thumbnailParams = new URL(media.thumbnailUri ?? "").searchParams;
  const backdropParams = new URL(media.backdropUri ?? "").searchParams;

  expect(media.thumbnailUri).toContain("/Items/item-1/Images/Primary");
  expect(thumbnailParams.get("tag")).toBe("primary-tag");
  expect(Number(thumbnailParams.get("maxWidth"))).toBeLessThanOrEqual(640);
  expect(thumbnailParams.get("quality")).not.toBeNull();
  expect(media.backdropUri).toContain("/Items/show-1/Images/Backdrop");
  expect(backdropParams.get("tag")).toBe("show-backdrop-tag");
  expect(backdropParams.get("maxWidth")).not.toBeNull();
  expect(backdropParams.get("quality")).not.toBeNull();
});

it("does not use episode backdrop as a fallback for episode preview", async () => {
  queueItems({
    Items: [
      {
        BackdropImageTags: ["episode-backdrop-tag"],
        Id: "item-1",
        Name: "Tagged Feature",
        ParentBackdropImageTags: null,
        ParentBackdropItemId: null,
        Type: "Episode",
      },
    ],
  });

  await expect(client.getRankedCurrentMedia()).resolves.toEqual(
    expect.objectContaining({ backdropUri: null }),
  );
});

it("allows playback when no show backdrop URL exists", async () => {
  queueItems({
    Items: [
      {
        Id: "item-1",
        Name: "Tagged Feature",
        RunTimeTicks: 13_800_000_000,
        SeriesId: "show-1",
        SeriesName: "Babar",
        Type: "Episode",
      },
    ],
  });

  await expect(client.getRankedCurrentMedia()).resolves.toEqual(
    expect.objectContaining({
      backdropUri: null,
      title: "Tagged Feature",
    }),
  );
});

it("rejects playback when Jellyfin does not return a playable source", async () => {
  queuePlaybackInfo({
    MediaSources: [{}],
    PlaySessionId: "play-session-1",
  });

  await expect(client.getPlaybackSource(currentMedia)).rejects.toThrow(
    "Unable to start playback.",
  );
});

it("reports playback start to Jellyfin playstate", async () => {
  await client.reportPlaybackStarted(
    {
      backdropUri: null,
      audioTracks: [],
      contentType: "progressive",
      itemId: "item-1",
      mediaSourceId: "media-source-1",
      playMethod: "DirectPlay",
      playSessionId: "play-session-1",
      resumePositionSeconds: 0,
      runtimeLabel: null,
      seriesId: null,
      seriesName: null,
      subtitleTracks: [],
      thumbnailUri: null,
      title: "Tagged Feature",
      uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    },
    3.5,
  );

  expect(postBody("/Sessions/Playing")).toEqual({
    CanSeek: true,
    ItemId: "item-1",
    MediaSourceId: "media-source-1",
    PlayMethod: "DirectPlay",
    PlaySessionId: "play-session-1",
    PositionTicks: 35_000_000,
  });
});

it("reports playback progress to Jellyfin playstate", async () => {
  await client.reportPlaybackProgress(
    {
      backdropUri: null,
      audioTracks: [],
      contentType: "progressive",
      itemId: "item-1",
      mediaSourceId: "media-source-1",
      playMethod: "DirectStream",
      playSessionId: "play-session-1",
      resumePositionSeconds: 0,
      runtimeLabel: null,
      seriesId: null,
      seriesName: null,
      subtitleTracks: [],
      thumbnailUri: null,
      title: "Tagged Feature",
      uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    },
    12,
    true,
  );

  expect(postBody("/Sessions/Playing/Progress")).toEqual({
    CanSeek: true,
    IsPaused: true,
    ItemId: "item-1",
    MediaSourceId: "media-source-1",
    PlayMethod: "DirectStream",
    PlaySessionId: "play-session-1",
    PositionTicks: 120_000_000,
  });
});

it("reports playback stopped to Jellyfin playstate with nullable identifiers", async () => {
  await client.reportPlaybackStopped(
    {
      backdropUri: null,
      audioTracks: [],
      contentType: "hls",
      itemId: "item-1",
      mediaSourceId: null,
      playMethod: "Transcode",
      playSessionId: null,
      resumePositionSeconds: 0,
      runtimeLabel: null,
      seriesId: null,
      seriesName: null,
      subtitleTracks: [],
      thumbnailUri: null,
      title: "Tagged Feature",
      uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    },
    15.25,
    true,
  );

  expect(postBody("/Sessions/Playing/Stopped")).toEqual({
    Failed: true,
    ItemId: "item-1",
    MediaSourceId: null,
    PlaySessionId: null,
    PositionTicks: 152_500_000,
  });
});
