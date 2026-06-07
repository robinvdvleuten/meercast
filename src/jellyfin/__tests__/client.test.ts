import {
  afterEach,
  beforeEach,
  describe,
  expect,
  it,
  jest,
} from "@jest/globals";
import { Jellyfin } from "@jellyfin/sdk";
import type {
  ItemsApiGetItemsRequest,
  ItemsApiGetResumeItemsRequest,
} from "@jellyfin/sdk/lib/generated-client/api/items-api";
import type { MediaInfoApiGetPostedPlaybackInfoRequest } from "@jellyfin/sdk/lib/generated-client/api/media-info-api";
import { getImageApi } from "@jellyfin/sdk/lib/utils/api/image-api";
import { getItemsApi } from "@jellyfin/sdk/lib/utils/api/items-api";
import { getMediaInfoApi } from "@jellyfin/sdk/lib/utils/api/media-info-api";
import { getPlaystateApi } from "@jellyfin/sdk/lib/utils/api/playstate-api";
import { getQuickConnectApi } from "@jellyfin/sdk/lib/utils/api/quick-connect-api";
import { getSystemApi } from "@jellyfin/sdk/lib/utils/api/system-api";
import { getUserApi } from "@jellyfin/sdk/lib/utils/api/user-api";

import {
  type JellyfinApi,
  authenticateQuickConnect,
  clearAccessToken,
  createJellyfinApi,
  findFirstTaggedVideo,
  getMeercastStartupMedia,
  getPlaybackSource,
  getPublicUsers,
  getRankedCurrentMedia,
  getRankedCurrentPlaybackSource,
  getRankedMeercastQueue,
  getRankedNextMedia,
  getRankedNextPlaybackSource,
  getServerInfo,
  normalizeServerUrl,
  pollQuickConnect,
  reportPlaybackProgress,
  reportPlaybackStarted,
  reportPlaybackStopped,
  startQuickConnect,
} from "../client";

jest.mock("@jellyfin/sdk", () => ({
  Jellyfin: jest.fn(),
}));

jest.mock("@jellyfin/sdk/lib/utils/api/quick-connect-api", () => ({
  getQuickConnectApi: jest.fn(),
}));

jest.mock("@jellyfin/sdk/lib/utils/api/image-api", () => ({
  getImageApi: jest.fn(),
}));

jest.mock("@jellyfin/sdk/lib/utils/api/items-api", () => ({
  getItemsApi: jest.fn(),
}));

jest.mock("@jellyfin/sdk/lib/utils/api/media-info-api", () => ({
  getMediaInfoApi: jest.fn(),
}));

jest.mock("@jellyfin/sdk/lib/utils/api/playstate-api", () => ({
  getPlaystateApi: jest.fn(),
}));

jest.mock("@jellyfin/sdk/lib/utils/api/system-api", () => ({
  getSystemApi: jest.fn(),
}));

jest.mock("@jellyfin/sdk/lib/utils/api/user-api", () => ({
  getUserApi: jest.fn(),
}));

jest.mock("expo-constants", () => ({
  __esModule: true,
  default: {
    expoConfig: {
      version: "1.2.3",
    },
  },
}));

const createApi = jest.fn();
const getPublicSystemInfo = jest.fn<
  () => Promise<{
    data: {
      ServerName: string;
      Version: string;
    };
  }>
>();
const getPublicUsersMock = jest.fn<
  () => Promise<{
    data: {
      Id: string;
      Name: string;
      Policy: object;
    }[];
  }>
>();
const getQuickConnectEnabled = jest.fn<() => Promise<{ data: boolean }>>();
const getItems = jest.fn<
  (request?: ItemsApiGetItemsRequest) => Promise<{
    data: {
      Items?: {
        BackdropImageTags?: string[] | null;
        Id?: string;
        ImageTags?: Record<string, string> | null;
        IndexNumber?: number | null;
        Name?: string | null;
        ParentBackdropImageTags?: string[] | null;
        ParentBackdropItemId?: string | null;
        ParentIndexNumber?: number | null;
        PremiereDate?: string | null;
        RunTimeTicks?: number | null;
        SeriesId?: string | null;
        SeriesName?: string | null;
        Tags?: string[] | null;
        Type?: string;
        UserData?: {
          LastPlayedDate?: string | null;
          PlayCount?: number;
          PlaybackPositionTicks?: number;
        };
      }[];
    };
  }>
>();
const getResumeItems = jest.fn<
  (request?: ItemsApiGetResumeItemsRequest) => Promise<{
    data: {
      Items?: {
        Id?: string;
        ImageTags?: Record<string, string> | null;
        Name?: string | null;
        ParentBackdropImageTags?: string[] | null;
        ParentBackdropItemId?: string | null;
        RunTimeTicks?: number | null;
        SeriesId?: string | null;
        SeriesName?: string | null;
        Tags?: string[] | null;
        Type?: string;
        UserData?: {
          LastPlayedDate?: string | null;
          PlayCount?: number;
          PlaybackPositionTicks?: number;
        };
      }[];
    };
  }>
>();
const getItemBackdropImageUrls = jest.fn<(_item?: unknown) => string[]>();
const getItemImageUrl =
  jest.fn<(_item?: unknown, _imageType?: unknown) => string | undefined>();
const getPostedPlaybackInfo = jest.fn<
  (request?: MediaInfoApiGetPostedPlaybackInfoRequest) => Promise<{
    data: {
      MediaSources?: {
        Id?: string | null;
        TranscodingUrl?: string | null;
      }[];
      PlaySessionId?: string | null;
    };
  }>
>();
const reportPlaybackProgressMock = jest.fn<() => Promise<void>>();
const reportPlaybackStartMock = jest.fn<() => Promise<void>>();
const reportPlaybackStoppedMock = jest.fn<() => Promise<void>>();
const initiateQuickConnect = jest.fn<
  () => Promise<{
    data: {
      Code?: string;
      Secret?: string;
    };
  }>
>();
const getQuickConnectState = jest.fn<
  () => Promise<{
    data: {
      Authenticated: boolean;
      Secret: string;
    };
  }>
>();
const authenticateWithQuickConnect = jest.fn<
  () => Promise<{
    data: {
      AccessToken: string;
      User: {
        Id: string;
        Name: string;
      };
    };
  }>
>();
const api = {
  accessToken: "",
  basePath: "https://jellyfin.example.test",
} as unknown as JellyfinApi;
const currentMedia = {
  backdropUri:
    "https://jellyfin.example.test/Items/show-1/Images/Backdrop?tag=show-backdrop-tag",
  itemId: "item-1",
  runtimeLabel: "23 min",
  seriesId: "show-1",
  seriesName: "Babar",
  thumbnailUri:
    "https://jellyfin.example.test/Items/item-1/Images/Primary?tag=primary-tag",
  title: "Tagged Feature",
};

const JellyfinMock = Jellyfin as unknown as jest.Mock;
const getImageApiMock = getImageApi as unknown as jest.Mock;
const getItemsApiMock = getItemsApi as unknown as jest.Mock;
const getMediaInfoApiMock = getMediaInfoApi as unknown as jest.Mock;
const getPlaystateApiMock = getPlaystateApi as unknown as jest.Mock;
const getQuickConnectApiMock = getQuickConnectApi as unknown as jest.Mock;
const getSystemApiMock = getSystemApi as unknown as jest.Mock;
const getUserApiMock = getUserApi as unknown as jest.Mock;
let consoleLogSpy: jest.SpiedFunction<typeof console.log>;

beforeEach(() => {
  jest.clearAllMocks();
  consoleLogSpy = jest
    .spyOn(console, "log")
    .mockImplementation(() => undefined);
  api.accessToken = "token";

  JellyfinMock.mockImplementation(() => ({ createApi }));
  createApi.mockReturnValue(api);
  getImageApiMock.mockReturnValue({
    getItemBackdropImageUrls,
    getItemImageUrl,
  });
  getItemsApiMock.mockReturnValue({ getItems, getResumeItems });
  getMediaInfoApiMock.mockReturnValue({ getPostedPlaybackInfo });
  getPlaystateApiMock.mockReturnValue({
    reportPlaybackProgress: reportPlaybackProgressMock,
    reportPlaybackStart: reportPlaybackStartMock,
    reportPlaybackStopped: reportPlaybackStoppedMock,
  });
  getSystemApiMock.mockReturnValue({ getPublicSystemInfo });
  getUserApiMock.mockReturnValue({
    getPublicUsers: getPublicUsersMock,
    authenticateWithQuickConnect,
  });
  getQuickConnectApiMock.mockReturnValue({
    getQuickConnectEnabled,
    initiateQuickConnect,
    getQuickConnectState,
  });
  getPublicSystemInfo.mockResolvedValue({
    data: {
      ServerName: "Home Jellyfin",
      Version: "10.11.10",
    },
  });
  getPublicUsersMock.mockResolvedValue({
    data: [
      { Id: "user-1", Name: "Alex", Policy: {} },
      { Id: "user-2", Name: "Sam", Policy: {} },
    ],
  });
  getItems.mockResolvedValue({
    data: {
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
    },
  });
  getResumeItems.mockResolvedValue({
    data: {
      Items: [],
    },
  });
  getItemBackdropImageUrls.mockReturnValue([
    "https://jellyfin.example.test/Items/show-1/Images/Backdrop?tag=show-backdrop-tag",
  ]);
  getItemImageUrl.mockReturnValue(
    "https://jellyfin.example.test/Items/item-1/Images/Primary?tag=primary-tag",
  );
  getPostedPlaybackInfo.mockResolvedValue({
    data: {
      MediaSources: [
        {
          Id: "media-source-1",
          TranscodingUrl:
            "https://jellyfin.example.test/videos/item-1/master.m3u8",
        },
      ],
      PlaySessionId: "play-session-1",
    },
  });
  getQuickConnectEnabled.mockResolvedValue({ data: true });
  initiateQuickConnect.mockResolvedValue({
    data: { Code: "ABC123", Secret: "secret-1" },
  });
  getQuickConnectState.mockResolvedValue({
    data: { Authenticated: true, Secret: "secret-1" },
  });
  authenticateWithQuickConnect.mockResolvedValue({
    data: {
      AccessToken: "access-token",
      User: { Id: "user-1", Name: "Alex" },
    },
  });
});

afterEach(() => {
  consoleLogSpy.mockRestore();
});

describe("createJellyfinApi", () => {
  it("normalizes user-entered server URLs before creating an API instance", () => {
    expect(createJellyfinApi("  http://192.0.2.10:8096///  ")).toBe(api);

    expect(JellyfinMock).toHaveBeenCalledWith({
      clientInfo: {
        name: "Meercast",
        version: "1.2.3",
      },
      deviceInfo: {
        name: "Meercast Development Device",
        id: "meercast-demo-device",
      },
    });
    expect(createApi).toHaveBeenCalledWith("http://192.0.2.10:8096");
  });

  it("rejects an empty server URL", () => {
    expect(() => normalizeServerUrl("   ")).toThrow(
      "Enter a Jellyfin server URL.",
    );
  });
});

it("fetches public system info for a provided API instance", async () => {
  await expect(getServerInfo(api)).resolves.toEqual({
    ServerName: "Home Jellyfin",
    Version: "10.11.10",
  });

  expect(getSystemApiMock).toHaveBeenCalledWith(api);
  expect(getPublicSystemInfo).toHaveBeenCalledWith();
});

it("fetches public users for a provided API instance", async () => {
  await expect(getPublicUsers(api)).resolves.toEqual([
    { Id: "user-1", Name: "Alex" },
    { Id: "user-2", Name: "Sam" },
  ]);

  expect(getUserApiMock).toHaveBeenCalledWith(api);
  expect(getPublicUsersMock).toHaveBeenCalledWith();
});

it("starts Quick Connect when enabled", async () => {
  await expect(startQuickConnect(api)).resolves.toEqual({
    code: "ABC123",
    secret: "secret-1",
  });

  expect(getQuickConnectApiMock).toHaveBeenCalledWith(api);
  expect(getQuickConnectEnabled).toHaveBeenCalledWith();
  expect(initiateQuickConnect).toHaveBeenCalledWith();
});

it("rejects Quick Connect when the server has it disabled", async () => {
  getQuickConnectEnabled.mockResolvedValueOnce({ data: false });

  await expect(startQuickConnect(api)).rejects.toThrow(
    "Quick Connect is not enabled on this server.",
  );
  expect(initiateQuickConnect).not.toHaveBeenCalled();
});

it("polls Quick Connect state with the secret request shape", async () => {
  await expect(pollQuickConnect(api, "secret-1")).resolves.toEqual({
    Authenticated: true,
    Secret: "secret-1",
  });

  expect(getQuickConnectState).toHaveBeenCalledWith({ secret: "secret-1" });
});

it("authenticates with Quick Connect using the secret request shape", async () => {
  await expect(authenticateQuickConnect(api, "secret-1")).resolves.toEqual({
    AccessToken: "access-token",
    User: { Id: "user-1", Name: "Alex" },
  });

  expect(authenticateWithQuickConnect).toHaveBeenCalledWith({
    quickConnectDto: {
      Secret: "secret-1",
    },
  });
});

it("clears memory-only access token state", () => {
  clearAccessToken(api);

  expect(api.accessToken).toBe("");
});

it("finds the first meercast-tagged video using server default order", async () => {
  await expect(findFirstTaggedVideo(api, "user-1")).resolves.toEqual(
    expect.objectContaining({
      Id: "item-1",
      ImageTags: { Primary: "primary-tag" },
      Name: "Tagged Feature",
      ParentBackdropImageTags: ["show-backdrop-tag"],
      ParentBackdropItemId: "show-1",
      RunTimeTicks: 13_800_000_000,
      SeriesName: "Babar",
      Type: "Episode",
    }),
  );

  expect(getItemsApiMock).toHaveBeenCalledWith(api);
  expect(getItems).toHaveBeenCalledWith({
    enableImages: true,
    enableImageTypes: ["Primary", "Backdrop"],
    imageTypeLimit: 1,
    includeItemTypes: ["Movie", "Episode", "Video", "MusicVideo", "Trailer"],
    limit: 1,
    mediaTypes: ["Video"],
    recursive: true,
    tags: ["meercast"],
    userId: "user-1",
  });
  const request = getItems.mock.calls[0][0];

  if (!request) {
    throw new Error("Expected getItems to be called with a request.");
  }

  expect(request.sortBy).toBeUndefined();
  expect(request.sortOrder).toBeUndefined();
});

it("allows missing backdrop metadata on a meercast-tagged video", async () => {
  getItems.mockResolvedValueOnce({
    data: {
      Items: [{ Id: "item-1", Name: "Tagged Feature", Type: "Episode" }],
    },
  });

  await expect(findFirstTaggedVideo(api, "user-1")).resolves.toEqual(
    expect.objectContaining({
      Id: "item-1",
      Name: "Tagged Feature",
    }),
  );
});

it("keeps the tagged query without explicit sort", async () => {
  await findFirstTaggedVideo(api, "user-1");

  const request = getItems.mock.calls[0][0];

  if (!request) {
    throw new Error("Expected getItems to be called with a request.");
  }

  expect(request.sortBy).toBeUndefined();
  expect(request.sortOrder).toBeUndefined();
});

it("resolves the ranked next meercast-tagged playback source", async () => {
  getItems.mockResolvedValueOnce({
    data: {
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
    },
  });

  await expect(
    getRankedNextPlaybackSource(api, "user-1", {
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-3",
      title: "Ranked Feature",
    }),
  );

  expect(getItems).toHaveBeenCalledWith({
    enableImages: true,
    enableImageTypes: ["Primary", "Backdrop"],
    enableUserData: true,
    imageTypeLimit: 1,
    includeItemTypes: ["Movie", "Episode", "Video", "MusicVideo", "Trailer"],
    limit: 25,
    mediaTypes: ["Video"],
    recursive: true,
    tags: ["meercast"],
    userId: "user-1",
  });
  const request = getItems.mock.calls[0][0];

  if (!request) {
    throw new Error("Expected getItems to be called with a request.");
  }

  expect(request.sortBy).toBeUndefined();
  expect(request.sortOrder).toBeUndefined();
  expect(getPostedPlaybackInfo).toHaveBeenCalledWith(
    expect.objectContaining({
      allowAudioStreamCopy: false,
      allowVideoStreamCopy: false,
      enableDirectPlay: false,
      enableDirectStream: false,
      enableTranscoding: true,
      itemId: "item-3",
      playbackInfoDto: expect.objectContaining({
        AllowAudioStreamCopy: false,
        AllowVideoStreamCopy: false,
        DeviceProfile: expect.objectContaining({
          TranscodingProfiles: [
            expect.objectContaining({
              Container: "ts",
              Protocol: "hls",
              Type: "Video",
            }),
          ],
        }),
        EnableDirectPlay: false,
        EnableDirectStream: false,
        EnableTranscoding: true,
        UserId: "user-1",
      }),
      userId: "user-1",
    }),
  );
});

it("maps tagged queue candidate play history fields", async () => {
  getItems.mockResolvedValueOnce({
    data: {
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
    },
  });

  await expect(
    getRankedNextPlaybackSource(api, "user-1", {
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("maps tagged queue sequence metadata for ranked candidates", async () => {
  getItems.mockResolvedValueOnce({
    data: {
      Items: [
        {
          Id: "episode-i",
          Name: "Episode I",
          PremiereDate: "1999-05-19T00:00:00.000Z",
          Tags: ["starwars"],
          Type: "Movie",
        },
        {
          Id: "episode-iv",
          Name: "Episode IV",
          PremiereDate: "1977-05-25T00:00:00.000Z",
          Tags: ["starwars"],
          Type: "Movie",
        },
      ],
    },
  });

  await expect(
    getRankedMeercastQueue(api, { userId: "user-1" }),
  ).resolves.toEqual([
    expect.objectContaining({ id: "episode-iv" }),
    expect.objectContaining({ id: "episode-i" }),
  ]);
});

it("resolves the ranked current playback source", async () => {
  getItems.mockResolvedValueOnce({
    data: {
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
    },
  });

  await expect(
    getRankedCurrentPlaybackSource(api, "user-1", {
      excludedSeriesId: "show-previous",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("prefers unfinished tagged queue candidates", async () => {
  getItems.mockResolvedValueOnce({
    data: {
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
    },
  });

  await expect(
    getRankedNextPlaybackSource(api, "user-1", {
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-3" }));
});

it("excludes the active tagged item from ranked candidates", async () => {
  getItems.mockResolvedValueOnce({
    data: {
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
    },
  });

  await expect(
    getRankedNextPlaybackSource(api, "user-1", {
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("ranks next candidates even when the current item is not in the queue page", async () => {
  getItems.mockResolvedValueOnce({
    data: {
      Items: [{ Id: "item-2", Name: "Next Feature", Type: "Episode" }],
    },
  });

  await expect(
    getRankedNextPlaybackSource(api, "user-1", {
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(expect.objectContaining({ itemId: "item-2" }));
});

it("returns null when no ranked tagged candidate is available", async () => {
  getItems.mockResolvedValueOnce({
    data: {
      Items: [{ Id: "item-1", Name: "Tagged Feature", Type: "Episode" }],
    },
  });

  await expect(
    getRankedNextPlaybackSource(api, "user-1", {
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toBeNull();
});

it("rejects ranked current lookup when no tagged candidate is available", async () => {
  getItems.mockResolvedValueOnce({ data: { Items: [] } });

  await expect(getRankedCurrentMedia(api, "user-1")).rejects.toThrow(
    "No meercast video found.",
  );
});

it("resolves lightweight ranked current metadata without playback negotiation", async () => {
  await expect(getRankedCurrentMedia(api, "user-1")).resolves.toEqual({
    backdropUri:
      "https://jellyfin.example.test/Items/show-1/Images/Backdrop?tag=show-backdrop-tag",
    itemId: "item-1",
    runtimeLabel: "23 min",
    seriesId: "show-1",
    seriesName: "Babar",
    thumbnailUri:
      "https://jellyfin.example.test/Items/item-1/Images/Primary?tag=primary-tag",
    title: "Tagged Feature",
  });

  expect(getPostedPlaybackInfo).not.toHaveBeenCalled();
});

it("uses the first partially watched tagged resume item for startup", async () => {
  getResumeItems.mockResolvedValueOnce({
    data: {
      Items: [
        {
          Id: "not-tagged",
          Name: "Not Tagged",
          Type: "Episode",
          UserData: { PlaybackPositionTicks: 120_000_000 },
        },
        {
          Id: "item-2",
          Name: "Resume Feature",
          SeriesId: "show-2",
          SeriesName: "Resume Show",
          Type: "Episode",
          UserData: { PlaybackPositionTicks: 180_000_000 },
        },
      ],
    },
  });
  getItems.mockResolvedValueOnce({
    data: {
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
    },
  });

  await expect(getMeercastStartupMedia(api, "user-1")).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-2",
      title: "Resume Feature",
    }),
  );

  expect(getResumeItems).toHaveBeenCalledWith({
    enableImages: true,
    enableImageTypes: ["Primary", "Backdrop"],
    enableUserData: true,
    imageTypeLimit: 1,
    includeItemTypes: ["Movie", "Episode", "Video", "MusicVideo", "Trailer"],
    limit: 25,
    mediaTypes: ["Video"],
    userId: "user-1",
  });
  const request = getResumeItems.mock.calls[0][0] as
    | Record<string, unknown>
    | undefined;

  expect(request?.sortBy).toBeUndefined();
  expect(request?.sortOrder).toBeUndefined();
  expect(getItems).toHaveBeenNthCalledWith(
    1,
    expect.objectContaining({
      ids: ["not-tagged", "item-2"],
      includeItemTypes: ["Movie", "Episode", "Video", "MusicVideo", "Trailer"],
      userId: "user-1",
    }),
  );
});

it("ignores resume items without a partial playback position", async () => {
  getResumeItems.mockResolvedValueOnce({
    data: {
      Items: [
        {
          Id: "item-2",
          Name: "Zero Position Resume",
          Type: "Episode",
          UserData: { PlaybackPositionTicks: 0 },
        },
      ],
    },
  });
  getItems
    .mockResolvedValueOnce({
      data: {
        Items: [
          {
            Id: "item-1",
            Name: "Ranked Fallback",
            Tags: ["meercast"],
            Type: "Episode",
          },
        ],
      },
    })
    .mockResolvedValueOnce({ data: { Items: [] } });

  await expect(getMeercastStartupMedia(api, "user-1")).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-1",
      title: "Ranked Fallback",
    }),
  );
});

it("uses a validated last active item only when still tagged and partially watched", async () => {
  getItems.mockResolvedValueOnce({
    data: {
      Items: [
        {
          Id: "item-active",
          Name: "Last Active",
          SeriesId: "show-active",
          Type: "Episode",
          UserData: { PlaybackPositionTicks: 120_000_000 },
        },
      ],
    },
  });

  await expect(
    getMeercastStartupMedia(api, "user-1", {
      lastActiveItemId: "item-active",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-active",
      title: "Last Active",
    }),
  );

  expect(getItems).toHaveBeenCalledWith(
    expect.objectContaining({
      ids: ["item-active"],
      tags: ["meercast"],
      userId: "user-1",
    }),
  );
});

it("falls back to ranked current when the last active hint is not resumable", async () => {
  getItems
    .mockResolvedValueOnce({
      data: {
        Items: [
          {
            Id: "item-active",
            Name: "Last Active",
            Type: "Episode",
            UserData: { PlaybackPositionTicks: 0 },
          },
        ],
      },
    })
    .mockResolvedValueOnce({
      data: {
        Items: [
          {
            Id: "item-ranked",
            Name: "Ranked Current",
            Type: "Episode",
          },
        ],
      },
    });

  await expect(
    getMeercastStartupMedia(api, "user-1", {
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
  getItems.mockResolvedValueOnce({
    data: {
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
    },
  });

  await expect(
    getRankedNextMedia(api, "user-1", {
      itemId: "item-1",
      seriesId: "show-1",
    }),
  ).resolves.toEqual(
    expect.objectContaining({
      itemId: "item-2",
      title: "Next Feature",
    }),
  );
  expect(getPostedPlaybackInfo).not.toHaveBeenCalled();
});

it("requires a transcoding URL for playback", async () => {
  await expect(getPlaybackSource(api, currentMedia, "user-1")).resolves.toEqual(
    {
      ...currentMedia,
      mediaSourceId: "media-source-1",
      playSessionId: "play-session-1",
      uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    },
  );

  expect(getMediaInfoApiMock).toHaveBeenCalledWith(api);
  expect(getPostedPlaybackInfo).toHaveBeenCalledWith(
    expect.objectContaining({
      allowAudioStreamCopy: false,
      allowVideoStreamCopy: false,
      enableDirectPlay: false,
      enableDirectStream: false,
      enableTranscoding: true,
      itemId: "item-1",
      playbackInfoDto: expect.objectContaining({
        DeviceProfile: expect.objectContaining({
          Name: "Meercast AVPlayer",
        }),
        UserId: "user-1",
      }),
      userId: "user-1",
    }),
  );
});

it("resolves relative Jellyfin transcoding URLs against the server URL", async () => {
  getPostedPlaybackInfo.mockResolvedValueOnce({
    data: {
      MediaSources: [
        {
          Id: "media-source-1",
          TranscodingUrl: "/videos/item-1/master.m3u8",
        },
      ],
      PlaySessionId: "play-session-1",
    },
  });

  await expect(getPlaybackSource(api, currentMedia, "user-1")).resolves.toEqual(
    expect.objectContaining({
      uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    }),
  );
});

it("does not use episode backdrop as a fallback for episode preview", async () => {
  getItems.mockResolvedValueOnce({
    data: {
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
    },
  });

  await getRankedCurrentMedia(api, "user-1");

  expect(getItemBackdropImageUrls).toHaveBeenCalledWith({
    Id: "item-1",
    ParentBackdropImageTags: null,
    ParentBackdropItemId: null,
  });
});

it("allows playback when no show backdrop URL exists", async () => {
  getItemBackdropImageUrls.mockReturnValueOnce([]);

  await expect(getRankedCurrentMedia(api, "user-1")).resolves.toEqual(
    expect.objectContaining({
      backdropUri: null,
      title: "Tagged Feature",
    }),
  );
});

it("rejects when no meercast-tagged video exists", async () => {
  getItems.mockResolvedValueOnce({ data: { Items: [] } });

  await expect(findFirstTaggedVideo(api, "user-1")).rejects.toThrow(
    "No meercast video found.",
  );
});

it("rejects playback when Jellyfin does not return a transcoding URL", async () => {
  getPostedPlaybackInfo.mockResolvedValueOnce({
    data: {
      MediaSources: [{}],
      PlaySessionId: "play-session-1",
    },
  });

  await expect(getPlaybackSource(api, currentMedia, "user-1")).rejects.toThrow(
    "The meercast video does not have a transcoding URL.",
  );
});

it("reports playback start to Jellyfin playstate", async () => {
  await reportPlaybackStarted(
    api,
    {
      backdropUri: null,
      itemId: "item-1",
      mediaSourceId: "media-source-1",
      playSessionId: "play-session-1",
      runtimeLabel: null,
      seriesId: null,
      seriesName: null,
      thumbnailUri: null,
      title: "Tagged Feature",
      uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    },
    3.5,
  );

  expect(getPlaystateApiMock).toHaveBeenCalledWith(api);
  expect(reportPlaybackStartMock).toHaveBeenCalledWith({
    playbackStartInfo: {
      CanSeek: true,
      ItemId: "item-1",
      MediaSourceId: "media-source-1",
      PlayMethod: "Transcode",
      PlaySessionId: "play-session-1",
      PositionTicks: 35_000_000,
    },
  });
});

it("reports playback progress to Jellyfin playstate", async () => {
  await reportPlaybackProgress(
    api,
    {
      backdropUri: null,
      itemId: "item-1",
      mediaSourceId: "media-source-1",
      playSessionId: "play-session-1",
      runtimeLabel: null,
      seriesId: null,
      seriesName: null,
      thumbnailUri: null,
      title: "Tagged Feature",
      uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    },
    12,
    true,
  );

  expect(reportPlaybackProgressMock).toHaveBeenCalledWith({
    playbackProgressInfo: {
      CanSeek: true,
      IsPaused: true,
      ItemId: "item-1",
      MediaSourceId: "media-source-1",
      PlayMethod: "Transcode",
      PlaySessionId: "play-session-1",
      PositionTicks: 120_000_000,
    },
  });
});

it("reports playback stopped to Jellyfin playstate with nullable identifiers", async () => {
  await reportPlaybackStopped(
    api,
    {
      backdropUri: null,
      itemId: "item-1",
      mediaSourceId: null,
      playSessionId: null,
      runtimeLabel: null,
      seriesId: null,
      seriesName: null,
      thumbnailUri: null,
      title: "Tagged Feature",
      uri: "https://jellyfin.example.test/videos/item-1/master.m3u8",
    },
    15.25,
    true,
  );

  expect(reportPlaybackStoppedMock).toHaveBeenCalledWith({
    playbackStopInfo: {
      Failed: true,
      ItemId: "item-1",
      MediaSourceId: null,
      PlaySessionId: null,
      PositionTicks: 152_500_000,
    },
  });
});
