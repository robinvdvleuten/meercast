import { Jellyfin, type Api } from "@jellyfin/sdk";
import type { AuthenticationResult } from "@jellyfin/sdk/lib/generated-client/models/authentication-result";
import type { BaseItemDto } from "@jellyfin/sdk/lib/generated-client/models/base-item-dto";
import type { BaseItemKind } from "@jellyfin/sdk/lib/generated-client/models/base-item-kind";
import type { DeviceProfile } from "@jellyfin/sdk/lib/generated-client/models/device-profile";
import type { ImageType } from "@jellyfin/sdk/lib/generated-client/models/image-type";
import type { ImageRequestParameters } from "@jellyfin/sdk/lib/models/api/image-request-parameters";
import { ItemFields } from "@jellyfin/sdk/lib/generated-client/models/item-fields";
import { ItemSortBy } from "@jellyfin/sdk/lib/generated-client/models/item-sort-by";
import type { MediaSourceInfo } from "@jellyfin/sdk/lib/generated-client/models/media-source-info";
import type { MediaStream } from "@jellyfin/sdk/lib/generated-client/models/media-stream";
import type { MediaType } from "@jellyfin/sdk/lib/generated-client/models/media-type";
import type { PlayMethod } from "@jellyfin/sdk/lib/generated-client/models/play-method";
import type { PlaybackProgressInfo } from "@jellyfin/sdk/lib/generated-client/models/playback-progress-info";
import type { PlaybackStartInfo } from "@jellyfin/sdk/lib/generated-client/models/playback-start-info";
import type { PlaybackStopInfo } from "@jellyfin/sdk/lib/generated-client/models/playback-stop-info";
import type { PublicSystemInfo } from "@jellyfin/sdk/lib/generated-client/models/public-system-info";
import type { QuickConnectResult } from "@jellyfin/sdk/lib/generated-client/models/quick-connect-result";
import type { SubtitleDeliveryMethod } from "@jellyfin/sdk/lib/generated-client/models/subtitle-delivery-method";
import type { UserItemDataDto } from "@jellyfin/sdk/lib/generated-client/models/user-item-data-dto";
import type { UserDto } from "@jellyfin/sdk/lib/generated-client/models/user-dto";
import { getImageApi } from "@jellyfin/sdk/lib/utils/api/image-api";
import { getQuickConnectApi } from "@jellyfin/sdk/lib/utils/api/quick-connect-api";
import { getItemsApi } from "@jellyfin/sdk/lib/utils/api/items-api";
import { getMediaInfoApi } from "@jellyfin/sdk/lib/utils/api/media-info-api";
import { getPlaystateApi } from "@jellyfin/sdk/lib/utils/api/playstate-api";
import { getSessionApi } from "@jellyfin/sdk/lib/utils/api/session-api";
import { getSystemApi } from "@jellyfin/sdk/lib/utils/api/system-api";
import { getTvShowsApi } from "@jellyfin/sdk/lib/utils/api/tv-shows-api";
import { getUserApi } from "@jellyfin/sdk/lib/utils/api/user-api";
import Constants from "expo-constants";

import {
  pushRecentItem,
  pushRecentSeries,
  rankPlaybackCandidates,
  type PlaybackCandidate,
} from "../playback/PlaybackCandidateRanker";
import { errorMessage, log } from "../logger";

export type JellyfinApi = Api;
export type ServerInfo = Pick<PublicSystemInfo, "ServerName" | "Version">;
export type PublicUser = Pick<UserDto, "Id" | "Name">;
const TAGGED_VIDEO_ITEM_KEYS = [
  "BackdropImageTags",
  "Id",
  "ImageTags",
  "IndexNumber",
  "Name",
  "ParentBackdropImageTags",
  "ParentBackdropItemId",
  "ParentIndexNumber",
  "PremiereDate",
  "RunTimeTicks",
  "SeriesId",
  "SeriesName",
  "Tags",
  "Type",
  "UserData",
] as const satisfies readonly (keyof BaseItemDto)[];

export type TaggedVideoItem = Pick<
  BaseItemDto,
  (typeof TAGGED_VIDEO_ITEM_KEYS)[number]
>;
export type QuickConnectSession = {
  code: string;
  secret: string;
};
export type QuickConnectAuthResult = Pick<
  AuthenticationResult,
  "AccessToken" | "User"
>;
export type CurrentMedia = {
  itemId: string;
  backdropUri: string | null;
  resumePositionSeconds: number;
  runtimeLabel: string | null;
  seriesId: string | null;
  seriesName: string | null;
  thumbnailUri: string | null;
  title: string;
};
export type PlaybackSource = CurrentMedia & {
  audioTracks: PlaybackAudioTrack[];
  contentType: PlaybackSourceContentType;
  headers?: Record<string, string>;
  mediaSourceId: string | null;
  playMethod: PlayMethod;
  playSessionId: string | null;
  subtitleTracks: PlaybackSubtitleTrack[];
  uri: string;
};
export type PlaybackSourceContentType = "hls" | "progressive";
export type PlaybackAudioTrack = {
  displayTitle: string | null;
  index: number;
  isDefault: boolean;
  language: string | null;
};
export type PlaybackSubtitleTrack = PlaybackAudioTrack & {
  deliveryMethod: SubtitleDeliveryMethod | null;
  isExternal: boolean;
  isForced: boolean;
};
export type RankedMeercastQueueOptions = {
  excludeItemIds?: readonly string[] | null;
  excludeSeriesIds?: readonly string[] | null;
  recentItemIds?: readonly string[] | null;
  recentSeriesIds?: readonly string[] | null;
  tag?: string;
  userId: string;
};
export type MeercastStartupMediaOptions = {
  lastActiveItemId?: string | null;
  recentItemIds?: readonly string[] | null;
  recentSeriesIds?: readonly string[] | null;
  tag?: string;
};
export type RankedMeercastCandidate = {
  id: string;
  item: TaggedVideoItem;
};
export type RankedMediaOptions = {
  recentItemIds?: readonly string[] | null;
  recentSeriesIds?: readonly string[] | null;
  tag?: string;
};
export type RankedNextMediaOptions = RankedMediaOptions & {
  excludeItemIds?: readonly string[] | null;
  excludeSeriesIds?: readonly string[] | null;
};
export type CurrentRef = Pick<CurrentMedia, "itemId" | "seriesId">;
export type JellyfinClient = ReturnType<typeof createClient>;

const MEERCAST_VIDEO_ITEM_TYPES: BaseItemKind[] = [
  "Movie",
  "Episode",
  "Video",
  "MusicVideo",
  "Trailer",
];
const VIDEO_MEDIA_TYPES: MediaType[] = ["Video"];
const PRIMARY_IMAGE_TYPE: ImageType = "Primary";
const BACKDROP_IMAGE_TYPE: ImageType = "Backdrop";
const PREVIEW_IMAGE_TYPES: ImageType[] = [
  PRIMARY_IMAGE_TYPE,
  BACKDROP_IMAGE_TYPE,
];
const PROGRESSIVE_DIRECT_PLAY_CONTAINERS = ["mp4", "m4v", "mov"];
const AVPLAYER_DEVICE_PROFILE: DeviceProfile = {
  DirectPlayProfiles: [
    {
      AudioCodec: "aac,mp3,ac3,eac3",
      Container: PROGRESSIVE_DIRECT_PLAY_CONTAINERS.join(","),
      Type: "Video",
      VideoCodec: "h264,hevc",
    },
  ],
  MaxStaticBitrate: 120_000_000,
  MaxStreamingBitrate: 120_000_000,
  Name: "Meercast AVPlayer",
  SubtitleProfiles: [
    {
      Format: "vtt",
      Method: "External",
    },
    {
      Format: "vtt",
      Method: "Hls",
    },
  ],
  TranscodingProfiles: [
    {
      AudioCodec: "aac,mp3,ac3,eac3",
      Container: "ts",
      Context: "Streaming",
      EnableSubtitlesInManifest: true,
      Protocol: "hls",
      Type: "Video",
      VideoCodec: "h264",
    },
  ],
};
const TICKS_PER_SECOND = 10_000_000;
// Random sample size for the tagged queue page. Large enough that the
// ranker sees a representative slice of the tagged library, and well above
// RECENT_ITEM_HISTORY_LIMIT so soft demotion always leaves fresh candidates.
const TAGGED_VIDEO_QUEUE_SAMPLE_LIMIT = 100;
// Tagged eligibility is filtered client-side, so a tagged resumable item
// beyond this page would silently miss and startup would skip resume. Keep
// the page comfortably larger than any realistic Continue Watching list.
const RESUME_ITEMS_LOOKUP_LIMIT = 100;
const SERIES_VIDEO_LOOKUP_LIMIT = 1_000;
const MEERCAST_ITEM_REQUEST = {
  enableImages: true,
  enableImageTypes: PREVIEW_IMAGE_TYPES,
  enableUserData: true,
  fields: [ItemFields.Tags],
  imageTypeLimit: 1,
  includeItemTypes: MEERCAST_VIDEO_ITEM_TYPES,
  mediaTypes: VIDEO_MEDIA_TYPES,
};

export function normalizeServerUrl(serverUrl: string): string {
  const trimmedUrl = serverUrl.trim().replace(/\/+$/, "");

  if (!trimmedUrl) {
    throw new Error("Enter a Jellyfin server URL.");
  }

  // Most Jellyfin clients treat a scheme-less host as https.
  const hasScheme = /^[a-z][a-z0-9+.-]*:\/\//i.test(trimmedUrl);
  const normalizedUrl = hasScheme ? trimmedUrl : `https://${trimmedUrl}`;

  let parsedUrl: URL;

  try {
    parsedUrl = new URL(normalizedUrl);
  } catch {
    throw new Error("Enter a valid Jellyfin server URL.");
  }

  if (parsedUrl.protocol !== "http:" && parsedUrl.protocol !== "https:") {
    throw new Error(
      "The Jellyfin server URL must start with http:// or https://.",
    );
  }

  return normalizedUrl;
}

export function createJellyfinApi(
  serverUrl: string,
  deviceId: string,
): JellyfinApi {
  const jellyfin = new Jellyfin({
    clientInfo: {
      name: "Meercast",
      version: Constants.expoConfig?.version ?? "0.0.0",
    },
    deviceInfo: {
      name: "Meercast",
      id: deviceId,
    },
  });

  return jellyfin.createApi(normalizeServerUrl(serverUrl));
}

export async function getServerInfo(api: JellyfinApi): Promise<ServerInfo> {
  const { data } = await getSystemApi(api).getPublicSystemInfo();

  return {
    ServerName: data.ServerName,
    Version: data.Version,
  };
}

export async function getPublicUsers(api: JellyfinApi): Promise<PublicUser[]> {
  const { data } = await getUserApi(api).getPublicUsers();

  return data.map((user) => ({
    Id: user.Id,
    Name: user.Name,
  }));
}

export async function startQuickConnect(
  api: JellyfinApi,
): Promise<QuickConnectSession> {
  const quickConnectApi = getQuickConnectApi(api);
  const { data: isEnabled } = await quickConnectApi.getQuickConnectEnabled();

  if (!isEnabled) {
    throw new Error("Quick Connect is not enabled on this server.");
  }

  const { data } = await quickConnectApi.initiateQuickConnect();
  const code = data.Code;
  const secret = data.Secret;

  if (!code || !secret) {
    throw new Error("The server did not return a Quick Connect code.");
  }

  return { code, secret };
}

export async function pollQuickConnect(
  api: JellyfinApi,
  secret: string,
): Promise<QuickConnectResult> {
  const { data } = await getQuickConnectApi(api).getQuickConnectState({
    secret,
  });

  return data;
}

export async function authenticateQuickConnect(
  api: JellyfinApi,
  secret: string,
): Promise<QuickConnectAuthResult> {
  const { data } = await getUserApi(api).authenticateWithQuickConnect({
    quickConnectDto: {
      Secret: secret,
    },
  });

  return {
    AccessToken: data.AccessToken,
    User: data.User,
  };
}

export function clearAccessToken(api: JellyfinApi): void {
  api.accessToken = "";
}

/**
 * Revokes an access token server-side (`/Sessions/Logout` via
 * `reportSessionEnded`) and clears it from the api. Quick Connect
 * authentication never sets `api.accessToken`, so the token to revoke is
 * passed explicitly and applied just for the revocation call. Revocation is
 * best-effort: a failure is logged, never thrown, and the local token is
 * cleared regardless.
 */
export async function revokeAccessToken(
  api: JellyfinApi,
  accessToken?: string | null,
): Promise<void> {
  if (accessToken) {
    api.accessToken = accessToken;

    try {
      await getSessionApi(api).reportSessionEnded();
      log.info("jellyfin.session_revoked");
    } catch (error) {
      log.warn("jellyfin.session_revoke_failed", {
        error: errorMessage(error),
      });
    }
  }

  clearAccessToken(api);
}

export function createClient(api: JellyfinApi, userId: string) {
  // Session-scoped series episode cache: shuffle and up-next resolution hit
  // the same series pages repeatedly, and the cache dies with the client
  // (a new session creates a new client). The promise is cached so
  // concurrent callers share one request; failures are evicted so the next
  // call retries.
  const seriesEpisodesCache = new Map<string, Promise<TaggedVideoItem[]>>();

  const fetchSeriesEpisodes: SeriesEpisodesFetcher = (seriesId) => {
    const cachedEpisodes = seriesEpisodesCache.get(seriesId);

    if (cachedEpisodes) {
      return cachedEpisodes;
    }

    const request = getSeriesEpisodesPage(api, userId, seriesId).catch(
      (error: unknown) => {
        seriesEpisodesCache.delete(seriesId);
        throw error;
      },
    );

    seriesEpisodesCache.set(seriesId, request);

    return request;
  };

  // Playback changes a series' watch state, so cached episode pages for
  // that series are stale once playback starts or stops.
  const invalidateSeriesEpisodes = (seriesId?: string | null) => {
    if (seriesId) {
      seriesEpisodesCache.delete(seriesId);
    }
  };

  return {
    getStartupMedia: (options: MeercastStartupMediaOptions = {}) =>
      getMeercastStartupMedia(api, userId, options, fetchSeriesEpisodes),
    getRankedQueue: (options: Omit<RankedMeercastQueueOptions, "userId">) =>
      getRankedMeercastQueue(api, { ...options, userId }),
    getRankedCurrentMedia: (options: RankedMediaOptions = {}) =>
      getRankedCurrentMedia(api, userId, options, fetchSeriesEpisodes),
    getRankedCurrentPlaybackSource: (options: RankedMediaOptions = {}) =>
      getRankedCurrentPlaybackSource(api, userId, options, fetchSeriesEpisodes),
    getRankedNextMedia: (
      current: CurrentRef,
      options: RankedNextMediaOptions = {},
    ) => getRankedNextMedia(api, userId, current, options, fetchSeriesEpisodes),
    getRankedNextPlaybackSource: (
      current: CurrentRef,
      options: RankedNextMediaOptions = {},
    ) =>
      getRankedNextPlaybackSource(
        api,
        userId,
        current,
        options,
        fetchSeriesEpisodes,
      ),
    getPlaybackSource: (media: CurrentMedia) =>
      getPlaybackSource(api, media, userId),
    reportPlaybackStarted: (
      media: PlaybackSource,
      positionSeconds?: number,
    ) => {
      invalidateSeriesEpisodes(media.seriesId);

      return reportPlaybackStarted(api, media, positionSeconds);
    },
    reportPlaybackProgress: (
      media: PlaybackSource,
      positionSeconds: number,
      isPaused: boolean,
    ) => reportPlaybackProgress(api, media, positionSeconds, isPaused),
    reportPlaybackStopped: (
      media: PlaybackSource,
      positionSeconds: number,
      failed?: boolean,
    ) => {
      invalidateSeriesEpisodes(media.seriesId);

      return reportPlaybackStopped(api, media, positionSeconds, failed);
    },
  };
}

function pick<TSource, TKey extends keyof TSource>(
  source: TSource,
  keys: readonly TKey[],
): Pick<TSource, TKey> {
  return Object.fromEntries(keys.map((key) => [key, source[key]])) as Pick<
    TSource,
    TKey
  >;
}

function toTaggedVideoItem(item: BaseItemDto): TaggedVideoItem {
  return pick(item, TAGGED_VIDEO_ITEM_KEYS);
}

function toPlaybackCandidate(
  item: TaggedVideoItem,
  tag: string,
): (RankedMeercastCandidate & PlaybackCandidate) | null {
  if (!item.Id) {
    return null;
  }

  const userData: UserItemDataDto | undefined = item.UserData;
  const normalizedTag = tag.toLowerCase();

  return {
    id: item.Id,
    item,
    airDate: item.PremiereDate,
    episodeIndex: item.IndexNumber,
    lastPlayedDate: userData?.LastPlayedDate,
    playbackPositionTicks: userData?.PlaybackPositionTicks,
    played: userData?.Played,
    seasonIndex: item.ParentIndexNumber,
    seriesId: item.SeriesId,
    sequenceTags: (item.Tags ?? []).filter(
      (candidateTag) => candidateTag.toLowerCase() !== normalizedTag,
    ),
  };
}

function isPartiallyWatched(item: TaggedVideoItem): boolean {
  return (item.UserData?.PlaybackPositionTicks ?? 0) > 0;
}

/**
 * Series progress means the episode was actually watched: marked played or
 * carrying a resume position. Jellyfin bumps `PlayCount`/`LastPlayedDate`
 * on playback *start*, so an episode that was opened and abandoned inside
 * the first few percent (position reset to 0, never played) must not count
 * as progress, or the series would skip past it forever.
 */
function hasPlaybackProgress(item: TaggedVideoItem): boolean {
  return isPartiallyWatched(item) || item.UserData?.Played === true;
}

function hasTag(item: TaggedVideoItem, tag: string): boolean {
  const normalizedTag = tag.toLowerCase();

  return (item.Tags ?? []).some(
    (candidateTag) => candidateTag.toLowerCase() === normalizedTag,
  );
}

async function getTaggedVideoQueuePage(
  api: JellyfinApi,
  userId: string,
  tag = "meercast",
): Promise<TaggedVideoItem[]> {
  const { data } = await getItemsApi(api).getItems({
    ...MEERCAST_ITEM_REQUEST,
    limit: TAGGED_VIDEO_QUEUE_SAMPLE_LIMIT,
    recursive: true,
    // Random server-side sampling so successive queue pages cover the whole
    // tagged library instead of always returning the same first page.
    sortBy: [ItemSortBy.Random],
    tags: [tag],
    userId,
  });

  return (data.Items ?? []).map(toTaggedVideoItem);
}

async function getResumeVideoPage(
  api: JellyfinApi,
  userId: string,
): Promise<TaggedVideoItem[]> {
  const { data } = await getItemsApi(api).getResumeItems({
    ...MEERCAST_ITEM_REQUEST,
    limit: RESUME_ITEMS_LOOKUP_LIMIT,
    userId,
  });

  return (data.Items ?? []).map(toTaggedVideoItem);
}

async function getItemById(
  api: JellyfinApi,
  userId: string,
  itemId: string,
): Promise<TaggedVideoItem | null> {
  const { data } = await getItemsApi(api).getItems({
    ...MEERCAST_ITEM_REQUEST,
    ids: [itemId],
    limit: 1,
    recursive: true,
    userId,
  });
  const item = data.Items?.[0];

  return item?.Id ? toTaggedVideoItem(item) : null;
}

type SeriesEpisodesFetcher = (seriesId: string) => Promise<TaggedVideoItem[]>;

async function getSeriesEpisodesPage(
  api: JellyfinApi,
  userId: string,
  seriesId: string,
): Promise<TaggedVideoItem[]> {
  const { data } = await getTvShowsApi(api).getEpisodes({
    enableImages: true,
    enableImageTypes: PREVIEW_IMAGE_TYPES,
    enableUserData: true,
    fields: [ItemFields.Tags],
    imageTypeLimit: 1,
    limit: SERIES_VIDEO_LOOKUP_LIMIT,
    seriesId,
    userId,
  });

  return (data.Items ?? [])
    .map(toTaggedVideoItem)
    .filter((item) => item.SeriesId === seriesId);
}

async function getTaggedSeriesIds(
  api: JellyfinApi,
  userId: string,
  seriesIds: readonly string[],
  tag: string,
): Promise<Set<string>> {
  if (seriesIds.length === 0) {
    return new Set();
  }

  const { data } = await getItemsApi(api).getItems({
    fields: [ItemFields.Tags],
    ids: [...seriesIds],
    includeItemTypes: ["Series"],
    limit: seriesIds.length,
    tags: [tag],
    userId,
  });

  return new Set(
    (data.Items ?? [])
      .map((item) => item.Id)
      .filter((id): id is string => Boolean(id)),
  );
}

async function resolveTaggedPlaybackEligibility(
  api: JellyfinApi,
  userId: string,
  items: readonly TaggedVideoItem[],
  tag: string,
): Promise<TaggedVideoItem[]> {
  if (items.length === 0) {
    return [];
  }

  const seriesIds = [
    ...new Set(
      items
        .filter((item) => !hasTag(item, tag))
        .map((item) => item.SeriesId)
        .filter((seriesId): seriesId is string => Boolean(seriesId)),
    ),
  ];
  const taggedSeriesIds = await getTaggedSeriesIds(api, userId, seriesIds, tag);

  return items.filter(
    (item) =>
      hasTag(item, tag) ||
      (item.SeriesId ? taggedSeriesIds.has(item.SeriesId) : false),
  );
}

async function findFirstResumableTaggedVideo(
  api: JellyfinApi,
  userId: string,
  tag = "meercast",
): Promise<TaggedVideoItem | null> {
  const resumeItems = await getResumeVideoPage(api, userId);
  const resumableItems = resumeItems.filter(
    (item) => item.Id && isPartiallyWatched(item),
  );
  const firstItem = resumableItems[0];

  if (firstItem?.Id && hasTag(firstItem, tag)) {
    log.info("jellyfin.resume_tagged_item_selected", {
      itemId: firstItem.Id,
      userId,
    });
    return firstItem;
  }

  const eligibleItems = await resolveTaggedPlaybackEligibility(
    api,
    userId,
    resumableItems,
    tag,
  );
  const item = eligibleItems[0];

  if (item?.Id) {
    log.info(
      hasTag(item, tag)
        ? "jellyfin.resume_tagged_item_selected"
        : "jellyfin.resume_series_tagged_item_selected",
      {
        itemId: item.Id,
        userId,
      },
    );
    return item;
  }

  log.info(
    resumableItems.length > 0
      ? "jellyfin.resume_tagged_item_no_match"
      : "jellyfin.resume_tagged_item_empty",
    {
      resumableItemCount: resumableItems.length,
      resumeItemCount: resumeItems.length,
      userId,
    },
  );
  return null;
}

function rankEpisodeNumber(value?: number | null): number {
  return value ?? Number.MAX_SAFE_INTEGER;
}

function rankEpisodeDate(value?: string | null): number {
  if (!value) {
    return Number.MAX_SAFE_INTEGER;
  }

  const timestamp = Date.parse(value);

  return Number.isNaN(timestamp) ? Number.MAX_SAFE_INTEGER : timestamp;
}

function compareSeriesPlaybackOrder(
  left: TaggedVideoItem,
  right: TaggedVideoItem,
): number {
  return (
    rankEpisodeNumber(left.ParentIndexNumber) -
      rankEpisodeNumber(right.ParentIndexNumber) ||
    rankEpisodeNumber(left.IndexNumber) -
      rankEpisodeNumber(right.IndexNumber) ||
    rankEpisodeDate(left.PremiereDate) - rankEpisodeDate(right.PremiereDate)
  );
}

function findNextInProgressSeriesItem(
  seriesItems: readonly TaggedVideoItem[],
  tag: string,
): TaggedVideoItem | null {
  const rankedPartialItem = rankPlaybackCandidates(
    seriesItems
      .map((seriesItem) => toPlaybackCandidate(seriesItem, tag))
      .filter((candidate) => candidate !== null),
  ).find((candidate) => isPartiallyWatched(candidate.item));

  if (rankedPartialItem) {
    return rankedPartialItem.item;
  }

  // First unplayed episode after the furthest progress, or the first
  // episode of a series with no progress at all. Only a fully watched
  // series (nothing unplayed after progress) falls back to the ranker.
  const orderedItems = [...seriesItems].sort(compareSeriesPlaybackOrder);
  let lastProgressIndex = -1;

  for (let index = orderedItems.length - 1; index >= 0; index -= 1) {
    if (hasPlaybackProgress(orderedItems[index])) {
      lastProgressIndex = index;
      break;
    }
  }

  return (
    orderedItems
      .slice(lastProgressIndex + 1)
      .find((seriesItem) => !hasPlaybackProgress(seriesItem)) ?? null
  );
}

/**
 * Resolves a series candidate to the episode that should actually play.
 * Excluded item ids (the item currently playing, shuffle history) are
 * dropped from the series page before resolution, so the current episode
 * can never come back as its own Up Next even while it is the series'
 * partially watched episode. Returns `null` when exclusion leaves nothing.
 */
async function resolveSeriesPlayableItem(
  item: TaggedVideoItem,
  tag: string,
  fetchSeriesEpisodes: SeriesEpisodesFetcher,
  excludeItemIds: readonly string[] = [],
): Promise<TaggedVideoItem | null> {
  if (!item.Id || !item.SeriesId) {
    return item;
  }

  const seriesPage = await fetchSeriesEpisodes(item.SeriesId);

  if (!seriesPage.some((seriesItem) => seriesItem.Id === item.Id)) {
    return item;
  }

  const excludedItemIds = new Set(excludeItemIds);
  const seriesItems = seriesPage.filter(
    (seriesItem) => !seriesItem.Id || !excludedItemIds.has(seriesItem.Id),
  );

  if (seriesItems.length === 0) {
    return null;
  }

  const nextInProgressItem = findNextInProgressSeriesItem(seriesItems, tag);

  if (nextInProgressItem) {
    return nextInProgressItem;
  }

  const rankedSeriesCandidate = rankPlaybackCandidates(
    seriesItems
      .map((seriesItem) => toPlaybackCandidate(seriesItem, tag))
      .filter((candidate) => candidate !== null),
  )[0];

  return rankedSeriesCandidate?.item ?? seriesItems[0];
}

async function toResolvedCurrentMedia(
  api: JellyfinApi,
  item: TaggedVideoItem,
  tag: string,
  fetchSeriesEpisodes: SeriesEpisodesFetcher,
): Promise<CurrentMedia> {
  return toCurrentMedia(
    api,
    (await resolveSeriesPlayableItem(item, tag, fetchSeriesEpisodes)) ?? item,
  );
}

async function isTaggedPlaybackEligible(
  api: JellyfinApi,
  userId: string,
  item: TaggedVideoItem,
  tag: string,
): Promise<boolean> {
  const [eligibleItem] = await resolveTaggedPlaybackEligibility(
    api,
    userId,
    [item],
    tag,
  );

  return Boolean(eligibleItem);
}

function rankMeercastQueueItems(
  items: readonly TaggedVideoItem[],
  {
    excludeItemIds,
    excludeSeriesIds,
    recentItemIds,
    recentSeriesIds,
    tag = "meercast",
  }: Omit<RankedMeercastQueueOptions, "userId"> = {},
): RankedMeercastCandidate[] {
  const candidates = items
    .map((item) => toPlaybackCandidate(item, tag))
    .filter((candidate) => candidate !== null);

  return rankPlaybackCandidates(candidates, {
    excludeItemIds,
    excludeSeriesIds,
    recentItemIds,
    recentSeriesIds,
  }).map(({ id, item }) => ({ id, item }));
}

async function getRankedMeercastQueue(
  api: JellyfinApi,
  { userId, ...options }: RankedMeercastQueueOptions,
): Promise<RankedMeercastCandidate[]> {
  const items = await getTaggedVideoQueuePage(
    api,
    userId,
    options.tag ?? "meercast",
  );

  return rankMeercastQueueItems(items, options);
}

async function getMeercastStartupMedia(
  api: JellyfinApi,
  userId: string,
  {
    lastActiveItemId,
    recentItemIds,
    recentSeriesIds,
    tag = "meercast",
  }: MeercastStartupMediaOptions = {},
  fetchSeriesEpisodes: SeriesEpisodesFetcher,
): Promise<CurrentMedia> {
  const resumeItem = await findFirstResumableTaggedVideo(api, userId, tag);

  if (resumeItem) {
    return toCurrentMedia(api, resumeItem);
  }

  // The last-active lookup and the ranked queue page are independent, so
  // fire them together (item lookup first): a stale hint no longer costs an
  // extra round trip before the ranked fallback can start. The queue page is
  // only awaited on the fallback path, so an accepted hint neither waits for
  // the sample nor fails when its prefetch does.
  const lastActiveItemPromise = lastActiveItemId
    ? getItemById(api, userId, lastActiveItemId)
    : Promise.resolve(null);
  const queuePagePromise = getTaggedVideoQueuePage(api, userId, tag);

  // Mark a discarded prefetch rejection as handled; awaiting the promise on
  // the fallback path still surfaces the original error.
  queuePagePromise.catch(() => undefined);

  const lastActiveItem = await lastActiveItemPromise;

  if (
    lastActiveItem &&
    isPartiallyWatched(lastActiveItem) &&
    (await isTaggedPlaybackEligible(api, userId, lastActiveItem, tag))
  ) {
    log.info("jellyfin.startup_media_last_active_selected", {
      itemId: lastActiveItem.Id,
      userId,
    });
    return toCurrentMedia(api, lastActiveItem);
  }

  const queueItems = await queuePagePromise;

  log.info("jellyfin.startup_media_ranked_fallback", {
    recentItemIdCount: recentItemIds?.length ?? 0,
    recentSeriesIds,
    userId,
  });

  const rankedCandidate = rankMeercastQueueItems(queueItems, {
    recentItemIds,
    recentSeriesIds,
    tag,
  })[0];

  if (!rankedCandidate) {
    throw new Error("No meercast video found.");
  }

  return toResolvedCurrentMedia(
    api,
    rankedCandidate.item,
    tag,
    fetchSeriesEpisodes,
  );
}

async function getRankedCurrentPlaybackSource(
  api: JellyfinApi,
  userId: string,
  options: RankedMediaOptions = {},
  fetchSeriesEpisodes: SeriesEpisodesFetcher,
): Promise<PlaybackSource> {
  const media = await getRankedCurrentMedia(
    api,
    userId,
    options,
    fetchSeriesEpisodes,
  );

  return getPlaybackSource(api, media, userId);
}

async function getRankedCurrentMedia(
  api: JellyfinApi,
  userId: string,
  { recentItemIds, recentSeriesIds, tag = "meercast" }: RankedMediaOptions = {},
  fetchSeriesEpisodes: SeriesEpisodesFetcher,
): Promise<CurrentMedia> {
  const rankedCandidates = await getRankedMeercastQueue(api, {
    recentItemIds,
    recentSeriesIds,
    tag,
    userId,
  });
  const rankedCandidate = rankedCandidates[0];

  if (!rankedCandidate) {
    throw new Error("No meercast video found.");
  }

  return toResolvedCurrentMedia(
    api,
    rankedCandidate.item,
    tag,
    fetchSeriesEpisodes,
  );
}

async function getRankedNextPlaybackSource(
  api: JellyfinApi,
  userId: string,
  current: CurrentRef,
  options: RankedNextMediaOptions = {},
  fetchSeriesEpisodes: SeriesEpisodesFetcher,
): Promise<PlaybackSource | null> {
  const media = await getRankedNextMedia(
    api,
    userId,
    current,
    options,
    fetchSeriesEpisodes,
  );

  return media ? getPlaybackSource(api, media, userId) : null;
}

async function getRankedNextMedia(
  api: JellyfinApi,
  userId: string,
  current: CurrentRef,
  {
    excludeItemIds,
    excludeSeriesIds,
    recentItemIds,
    recentSeriesIds,
    tag = "meercast",
  }: RankedNextMediaOptions = {},
  fetchSeriesEpisodes: SeriesEpisodesFetcher,
): Promise<CurrentMedia | null> {
  const excludedItemIds = [current.itemId, ...(excludeItemIds ?? [])];
  const rankedCandidates = await getRankedMeercastQueue(api, {
    excludeItemIds: excludedItemIds,
    excludeSeriesIds,
    // The current item is excluded outright above; pushing it into the
    // recency context keeps the demotion window correct regardless.
    recentItemIds: pushRecentItem(recentItemIds, current.itemId),
    recentSeriesIds: pushRecentSeries(recentSeriesIds, current.seriesId),
    tag,
    userId,
  });
  // A series whose remaining episodes are all excluded resolves to nothing;
  // move on to the next ranked candidate of another series rather than
  // handing back the current item.
  const exhaustedSeriesIds = new Set<string>();

  for (const { item } of rankedCandidates) {
    if (item.SeriesId && exhaustedSeriesIds.has(item.SeriesId)) {
      continue;
    }

    const resolvedItem = await resolveSeriesPlayableItem(
      item,
      tag,
      fetchSeriesEpisodes,
      excludedItemIds,
    );

    if (resolvedItem) {
      return toCurrentMedia(api, resolvedItem);
    }

    if (item.SeriesId) {
      exhaustedSeriesIds.add(item.SeriesId);
    }
  }

  return null;
}

function formatRuntimeLabel(runTimeTicks?: number | null): string | null {
  if (!runTimeTicks) {
    return null;
  }

  const minutes = Math.round(runTimeTicks / 10_000_000 / 60);

  return minutes > 0 ? `${minutes} min` : null;
}

function toResumePositionSeconds(
  playbackPositionTicks?: number | null,
): number {
  if (
    typeof playbackPositionTicks !== "number" ||
    !Number.isFinite(playbackPositionTicks) ||
    playbackPositionTicks <= 0
  ) {
    return 0;
  }

  return playbackPositionTicks / TICKS_PER_SECOND;
}

// Server-side resize hints. Jellyfin serves the original file without them,
// so every preview thumbnail and backdrop would download at full size. The
// thumbnail renders at most ~220pt wide (see `theme.thumbnailWidth`), so a
// 640px cap keeps it sharp on a 2x display; the backdrop fills the screen.
const THUMBNAIL_IMAGE_PARAMS: ImageRequestParameters = {
  maxWidth: 640,
  quality: 80,
};
const BACKDROP_IMAGE_PARAMS: ImageRequestParameters = {
  maxWidth: 1920,
  quality: 80,
};

function getShowBackdropUri(
  api: JellyfinApi,
  item: TaggedVideoItem,
): string | null {
  const imageApi = getImageApi(api);
  const backdropSource =
    item.Type === "Episode"
      ? {
          Id: item.Id,
          ParentBackdropImageTags: item.ParentBackdropImageTags,
          ParentBackdropItemId: item.ParentBackdropItemId,
        }
      : item;

  return (
    imageApi.getItemBackdropImageUrls(
      backdropSource,
      BACKDROP_IMAGE_PARAMS,
    )[0] ?? null
  );
}

function getThumbnailUri(
  api: JellyfinApi,
  item: TaggedVideoItem,
): string | null {
  return (
    getImageApi(api).getItemImageUrl(
      item,
      PRIMARY_IMAGE_TYPE,
      THUMBNAIL_IMAGE_PARAMS,
    ) ?? null
  );
}

function toAbsoluteJellyfinUrl(api: JellyfinApi, uri: string): string {
  return new URL(uri, `${api.basePath}/`).toString();
}

function normalizeContainer(container?: string | null): string | null {
  return container?.split(",")[0]?.trim().toLowerCase() || null;
}

function isProgressiveDirectPlayContainer(container?: string | null): boolean {
  const normalizedContainer = normalizeContainer(container);

  return (
    normalizedContainer !== null &&
    PROGRESSIVE_DIRECT_PLAY_CONTAINERS.includes(normalizedContainer)
  );
}

function buildPlaybackHeaders(
  api: JellyfinApi,
  mediaSource: MediaSourceInfo,
): Record<string, string> {
  const requiredHeaders = Object.fromEntries(
    Object.entries(mediaSource.RequiredHttpHeaders ?? {}).filter(
      (entry): entry is [string, string] => entry[1] !== null,
    ),
  );

  return {
    Authorization: api.authorizationHeader,
    ...requiredHeaders,
  };
}

function hasStreamIndex(stream: MediaStream): stream is MediaStream & {
  Index: number;
} {
  return typeof stream.Index === "number";
}

function toPlaybackAudioTrack(stream: MediaStream & { Index: number }) {
  return {
    displayTitle: stream.DisplayTitle ?? null,
    index: stream.Index,
    isDefault: stream.IsDefault ?? false,
    language: stream.Language ?? null,
  };
}

function toPlaybackSubtitleTrack(stream: MediaStream & { Index: number }) {
  return {
    ...toPlaybackAudioTrack(stream),
    deliveryMethod: stream.DeliveryMethod ?? null,
    isExternal: stream.IsExternal ?? false,
    isForced: stream.IsForced ?? false,
  };
}

function toPlaybackTrackMetadata(
  mediaSource: MediaSourceInfo,
): Pick<PlaybackSource, "audioTracks" | "subtitleTracks"> {
  const mediaStreams = mediaSource.MediaStreams ?? [];

  return {
    audioTracks: mediaStreams
      .filter(hasStreamIndex)
      .filter((stream) => stream.Type === "Audio")
      .map(toPlaybackAudioTrack),
    subtitleTracks: mediaStreams
      .filter(hasStreamIndex)
      .filter((stream) => stream.Type === "Subtitle")
      .map(toPlaybackSubtitleTrack),
  };
}

function buildVideoStreamUrl(
  api: JellyfinApi,
  itemId: string,
  container: string,
  params: Record<string, boolean | string | undefined>,
): string {
  return api.getUri(
    `/Videos/${encodeURIComponent(itemId)}/stream.${container}`,
    params,
  );
}

function buildDirectPlaySource(
  api: JellyfinApi,
  media: CurrentMedia,
  mediaSource: MediaSourceInfo,
  playSessionId: string | null,
): PlaybackSource | null {
  const container = normalizeContainer(mediaSource.Container);

  if (
    !mediaSource.SupportsDirectPlay ||
    !mediaSource.Id ||
    !container ||
    !isProgressiveDirectPlayContainer(container)
  ) {
    return null;
  }

  return {
    ...media,
    ...toPlaybackTrackMetadata(mediaSource),
    contentType: "progressive",
    headers: buildPlaybackHeaders(api, mediaSource),
    mediaSourceId: mediaSource.Id,
    playMethod: "DirectPlay",
    playSessionId,
    uri: buildVideoStreamUrl(api, media.itemId, container, {
      deviceId: api.deviceInfo.id,
      mediaSourceId: mediaSource.Id,
      playSessionId: playSessionId ?? undefined,
      static: true,
    }),
  };
}

function buildDirectStreamSource(
  api: JellyfinApi,
  media: CurrentMedia,
  mediaSource: MediaSourceInfo,
  playSessionId: string | null,
): PlaybackSource | null {
  if (!mediaSource.SupportsDirectStream || !mediaSource.Id) {
    return null;
  }

  return {
    ...media,
    ...toPlaybackTrackMetadata(mediaSource),
    contentType: "progressive",
    headers: buildPlaybackHeaders(api, mediaSource),
    mediaSourceId: mediaSource.Id,
    playMethod: "DirectStream",
    playSessionId,
    uri: buildVideoStreamUrl(api, media.itemId, "mp4", {
      allowAudioStreamCopy: true,
      allowVideoStreamCopy: true,
      deviceId: api.deviceInfo.id,
      enableAutoStreamCopy: true,
      mediaSourceId: mediaSource.Id,
      playSessionId: playSessionId ?? undefined,
    }),
  };
}

function buildTranscodeSource(
  api: JellyfinApi,
  media: CurrentMedia,
  mediaSource: MediaSourceInfo,
  playSessionId: string | null,
): PlaybackSource | null {
  if (!mediaSource.TranscodingUrl) {
    return null;
  }

  return {
    ...media,
    ...toPlaybackTrackMetadata(mediaSource),
    contentType: "hls",
    mediaSourceId: mediaSource.Id ?? null,
    playMethod: "Transcode",
    playSessionId,
    uri: toAbsoluteJellyfinUrl(api, mediaSource.TranscodingUrl),
  };
}

function selectPlaybackSource(
  api: JellyfinApi,
  media: CurrentMedia,
  mediaSources: MediaSourceInfo[],
  playSessionId: string | null,
): PlaybackSource | null {
  for (const mediaSource of mediaSources) {
    const directPlaySource = buildDirectPlaySource(
      api,
      media,
      mediaSource,
      playSessionId,
    );

    if (directPlaySource) {
      return directPlaySource;
    }
  }

  for (const mediaSource of mediaSources) {
    const directStreamSource = buildDirectStreamSource(
      api,
      media,
      mediaSource,
      playSessionId,
    );

    if (directStreamSource) {
      return directStreamSource;
    }
  }

  for (const mediaSource of mediaSources) {
    const transcodeSource = buildTranscodeSource(
      api,
      media,
      mediaSource,
      playSessionId,
    );

    if (transcodeSource) {
      return transcodeSource;
    }
  }

  return null;
}

function toCurrentMedia(api: JellyfinApi, item: TaggedVideoItem): CurrentMedia {
  if (!item.Id) {
    throw new Error("The meercast video is missing an item id.");
  }

  return {
    backdropUri: getShowBackdropUri(api, item),
    itemId: item.Id,
    resumePositionSeconds: toResumePositionSeconds(
      item.UserData?.PlaybackPositionTicks,
    ),
    runtimeLabel: formatRuntimeLabel(item.RunTimeTicks),
    seriesId: item.SeriesId ?? null,
    seriesName: item.SeriesName ?? null,
    thumbnailUri: getThumbnailUri(api, item),
    title: item.Name ?? "Meercast video",
  };
}

async function getPlaybackSource(
  api: JellyfinApi,
  media: CurrentMedia,
  userId: string,
): Promise<PlaybackSource> {
  if (!media.itemId) {
    throw new Error("The meercast video is missing an item id.");
  }

  const { data } = await getMediaInfoApi(api).getPostedPlaybackInfo({
    allowAudioStreamCopy: true,
    allowVideoStreamCopy: true,
    enableDirectPlay: true,
    enableDirectStream: true,
    enableTranscoding: true,
    itemId: media.itemId,
    playbackInfoDto: {
      AllowAudioStreamCopy: true,
      AllowVideoStreamCopy: true,
      DeviceProfile: AVPLAYER_DEVICE_PROFILE,
      EnableDirectPlay: true,
      EnableDirectStream: true,
      EnableTranscoding: true,
      UserId: userId,
    },
    userId,
  });
  const source = selectPlaybackSource(
    api,
    media,
    data.MediaSources ?? [],
    data.PlaySessionId ?? null,
  );

  if (!source) {
    throw new Error("Unable to start playback.");
  }

  return source;
}

function secondsToTicks(positionSeconds: number): number {
  return Math.max(0, Math.round(positionSeconds * TICKS_PER_SECOND));
}

function buildPlaybackInfo(
  media: PlaybackSource,
  positionSeconds: number,
): Pick<
  PlaybackStartInfo & PlaybackProgressInfo & PlaybackStopInfo,
  "ItemId" | "MediaSourceId" | "PlaySessionId" | "PositionTicks"
> {
  return {
    ItemId: media.itemId,
    MediaSourceId: media.mediaSourceId,
    PlaySessionId: media.playSessionId,
    PositionTicks: secondsToTicks(positionSeconds),
  };
}

async function reportPlaybackStarted(
  api: JellyfinApi,
  media: PlaybackSource,
  positionSeconds = 0,
): Promise<void> {
  await getPlaystateApi(api).reportPlaybackStart({
    playbackStartInfo: {
      ...buildPlaybackInfo(media, positionSeconds),
      CanSeek: true,
      PlayMethod: media.playMethod,
    },
  });
}

async function reportPlaybackProgress(
  api: JellyfinApi,
  media: PlaybackSource,
  positionSeconds: number,
  isPaused: boolean,
): Promise<void> {
  await getPlaystateApi(api).reportPlaybackProgress({
    playbackProgressInfo: {
      ...buildPlaybackInfo(media, positionSeconds),
      CanSeek: true,
      IsPaused: isPaused,
      PlayMethod: media.playMethod,
    },
  });
}

async function reportPlaybackStopped(
  api: JellyfinApi,
  media: PlaybackSource,
  positionSeconds: number,
  failed = false,
): Promise<void> {
  await getPlaystateApi(api).reportPlaybackStopped({
    playbackStopInfo: {
      ...buildPlaybackInfo(media, positionSeconds),
      Failed: failed,
    },
  });
}
