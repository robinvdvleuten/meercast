import { Jellyfin, type Api } from "@jellyfin/sdk";
import type { AuthenticationResult } from "@jellyfin/sdk/lib/generated-client/models/authentication-result";
import type { BaseItemDto } from "@jellyfin/sdk/lib/generated-client/models/base-item-dto";
import type { BaseItemKind } from "@jellyfin/sdk/lib/generated-client/models/base-item-kind";
import type { ImageType } from "@jellyfin/sdk/lib/generated-client/models/image-type";
import type { MediaType } from "@jellyfin/sdk/lib/generated-client/models/media-type";
import type { PlayMethod } from "@jellyfin/sdk/lib/generated-client/models/play-method";
import type { PlaybackProgressInfo } from "@jellyfin/sdk/lib/generated-client/models/playback-progress-info";
import type { PlaybackStartInfo } from "@jellyfin/sdk/lib/generated-client/models/playback-start-info";
import type { PlaybackStopInfo } from "@jellyfin/sdk/lib/generated-client/models/playback-stop-info";
import type { PublicSystemInfo } from "@jellyfin/sdk/lib/generated-client/models/public-system-info";
import type { QuickConnectResult } from "@jellyfin/sdk/lib/generated-client/models/quick-connect-result";
import type { UserItemDataDto } from "@jellyfin/sdk/lib/generated-client/models/user-item-data-dto";
import type { UserDto } from "@jellyfin/sdk/lib/generated-client/models/user-dto";
import { getImageApi } from "@jellyfin/sdk/lib/utils/api/image-api";
import { getQuickConnectApi } from "@jellyfin/sdk/lib/utils/api/quick-connect-api";
import { getItemsApi } from "@jellyfin/sdk/lib/utils/api/items-api";
import { getMediaInfoApi } from "@jellyfin/sdk/lib/utils/api/media-info-api";
import { getPlaystateApi } from "@jellyfin/sdk/lib/utils/api/playstate-api";
import { getSystemApi } from "@jellyfin/sdk/lib/utils/api/system-api";
import { getUserApi } from "@jellyfin/sdk/lib/utils/api/user-api";
import Constants from "expo-constants";

import { rankPlaybackCandidates } from "../playback/PlaybackCandidateRanker";

const DEVELOPMENT_DEVICE_ID = "meercast-demo-device";

export type JellyfinApi = Api;
export type ServerInfo = Pick<PublicSystemInfo, "ServerName" | "Version">;
export type PublicUser = Pick<UserDto, "Id" | "Name">;
export type TaggedVideoItem = Pick<
  BaseItemDto,
  | "BackdropImageTags"
  | "Id"
  | "ImageTags"
  | "IndexNumber"
  | "Name"
  | "ParentBackdropImageTags"
  | "ParentBackdropItemId"
  | "ParentIndexNumber"
  | "RunTimeTicks"
  | "SeriesId"
  | "SeriesName"
  | "Type"
  | "UserData"
>;
export type QuickConnectSession = {
  code: string;
  secret: string;
};
export type QuickConnectAuthResult = Pick<
  AuthenticationResult,
  "AccessToken" | "User"
>;
export type PlaybackSource = {
  itemId: string;
  mediaSourceId: string | null;
  playSessionId: string | null;
  backdropUri: string | null;
  runtimeLabel: string | null;
  seriesName: string | null;
  thumbnailUri: string | null;
  title: string;
  uri: string;
};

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
const TRANSCODE_PLAY_METHOD: PlayMethod = "Transcode";
const TICKS_PER_SECOND = 10_000_000;
const NEXT_TAGGED_VIDEO_LOOKUP_LIMIT = 25;

export function normalizeServerUrl(serverUrl: string): string {
  const normalizedUrl = serverUrl.trim().replace(/\/+$/, "");

  if (!normalizedUrl) {
    throw new Error("Enter a Jellyfin server URL.");
  }

  return normalizedUrl;
}

export function createJellyfinApi(serverUrl: string): JellyfinApi {
  const jellyfin = new Jellyfin({
    clientInfo: {
      name: "Meercast",
      version: Constants.expoConfig?.version ?? "0.0.0",
    },
    deviceInfo: {
      name: "Meercast Development Device",
      id: DEVELOPMENT_DEVICE_ID,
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

export async function findFirstTaggedVideo(
  api: JellyfinApi,
  userId: string,
  tag = "meercast",
): Promise<TaggedVideoItem> {
  const { data } = await getItemsApi(api).getItems({
    includeItemTypes: MEERCAST_VIDEO_ITEM_TYPES,
    enableImages: true,
    enableImageTypes: PREVIEW_IMAGE_TYPES,
    imageTypeLimit: 1,
    limit: 1,
    mediaTypes: VIDEO_MEDIA_TYPES,
    recursive: true,
    tags: [tag],
    userId,
  });
  const item = data.Items?.[0];

  if (!item?.Id) {
    throw new Error("No meercast video found.");
  }

  return toTaggedVideoItem(item);
}

function toTaggedVideoItem(item: BaseItemDto): TaggedVideoItem {
  return {
    BackdropImageTags: item.BackdropImageTags,
    Id: item.Id,
    ImageTags: item.ImageTags,
    IndexNumber: item.IndexNumber,
    Name: item.Name,
    ParentBackdropImageTags: item.ParentBackdropImageTags,
    ParentBackdropItemId: item.ParentBackdropItemId,
    ParentIndexNumber: item.ParentIndexNumber,
    RunTimeTicks: item.RunTimeTicks,
    SeriesId: item.SeriesId,
    SeriesName: item.SeriesName,
    Type: item.Type,
    UserData: item.UserData,
  };
}

function toPlaybackCandidate(item: TaggedVideoItem): {
  id: string;
  item: TaggedVideoItem;
  lastPlayedDate?: string | null;
  playCount?: number | null;
  playbackPositionTicks?: number | null;
  seriesId?: string | null;
} | null {
  if (!item.Id) {
    return null;
  }

  const userData: UserItemDataDto | undefined = item.UserData;

  return {
    id: item.Id,
    item,
    lastPlayedDate: userData?.LastPlayedDate,
    playCount: userData?.PlayCount,
    playbackPositionTicks: userData?.PlaybackPositionTicks,
    seriesId: item.SeriesId,
  };
}

export async function getRankedNextPlaybackSource(
  api: JellyfinApi,
  userId: string,
  currentItemId: string,
  tag = "meercast",
): Promise<PlaybackSource | null> {
  const { data } = await getItemsApi(api).getItems({
    includeItemTypes: MEERCAST_VIDEO_ITEM_TYPES,
    enableUserData: true,
    enableImages: true,
    enableImageTypes: PREVIEW_IMAGE_TYPES,
    imageTypeLimit: 1,
    limit: NEXT_TAGGED_VIDEO_LOOKUP_LIMIT,
    mediaTypes: VIDEO_MEDIA_TYPES,
    recursive: true,
    tags: [tag],
    userId,
  });
  const items = (data.Items ?? []).map(toTaggedVideoItem);
  const activeItem = items.find((item) => item.Id === currentItemId);
  const activeCandidate = activeItem ? toPlaybackCandidate(activeItem) : null;

  if (!activeCandidate) {
    return null;
  }

  const candidates = items
    .filter((item) => item.Id !== currentItemId)
    .map(toPlaybackCandidate)
    .filter((candidate) => candidate !== null);
  const rankedCandidate = rankPlaybackCandidates(activeCandidate, candidates);

  return rankedCandidate
    ? getPlaybackSource(api, rankedCandidate.item, userId)
    : null;
}

function formatRuntimeLabel(runTimeTicks?: number | null): string | null {
  if (!runTimeTicks) {
    return null;
  }

  const minutes = Math.round(runTimeTicks / 10_000_000 / 60);

  return minutes > 0 ? `${minutes} min` : null;
}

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

  return imageApi.getItemBackdropImageUrls(backdropSource)[0] ?? null;
}

function getThumbnailUri(
  api: JellyfinApi,
  item: TaggedVideoItem,
): string | null {
  return getImageApi(api).getItemImageUrl(item, PRIMARY_IMAGE_TYPE) ?? null;
}

export async function getPlaybackSource(
  api: JellyfinApi,
  item: TaggedVideoItem,
  userId: string,
): Promise<PlaybackSource> {
  if (!item.Id) {
    throw new Error("The meercast video is missing an item id.");
  }

  const { data } = await getMediaInfoApi(api).getPostedPlaybackInfo({
    enableDirectPlay: false,
    enableDirectStream: false,
    enableTranscoding: true,
    itemId: item.Id,
    userId,
  });
  const uri = data.MediaSources?.[0]?.TranscodingUrl;
  const mediaSourceId = data.MediaSources?.[0]?.Id ?? null;

  if (!uri) {
    throw new Error("The meercast video does not have a transcoding URL.");
  }

  return {
    backdropUri: getShowBackdropUri(api, item),
    itemId: item.Id,
    mediaSourceId,
    playSessionId: data.PlaySessionId ?? null,
    runtimeLabel: formatRuntimeLabel(item.RunTimeTicks),
    seriesName: item.SeriesName ?? null,
    thumbnailUri: getThumbnailUri(api, item),
    title: item.Name ?? "Meercast video",
    uri,
  };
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

export async function reportPlaybackStarted(
  api: JellyfinApi,
  media: PlaybackSource,
  positionSeconds = 0,
): Promise<void> {
  await getPlaystateApi(api).reportPlaybackStart({
    playbackStartInfo: {
      ...buildPlaybackInfo(media, positionSeconds),
      CanSeek: true,
      PlayMethod: TRANSCODE_PLAY_METHOD,
    },
  });
}

export async function reportPlaybackProgress(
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
      PlayMethod: TRANSCODE_PLAY_METHOD,
    },
  });
}

export async function reportPlaybackStopped(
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
