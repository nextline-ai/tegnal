// Ported from the image and video arrangement tests in native-ios/TEGNALTests/FolderRuleTests.swift.

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_models.dart';
import 'package:tegnal/core/storage/folder_arrangement.dart';
import 'package:tegnal/core/storage/media_arrangement.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/video/video_models.dart';
import 'package:tegnal/presentation/booru/booru_common.dart';

BooruPost post(int id, {required List<String> artists, List<String> copyright = const [], int score = 0}) {
  final categories = <String, int>{for (final tag in artists) tag: 1, for (final tag in copyright) tag: 3};
  return BooruPost(
    serverID: 's',
    postID: id,
    width: 1,
    height: 1,
    tags: [...artists, ...copyright],
    artists: artists,
    rating: 'g',
    score: score,
    fileExtension: 'jpg',
    tagCategories: categories.isEmpty ? null : categories,
  );
}

VideoItem video(String key, String title, {String? uploader, int duration = 0}) => VideoItem(
  key: key,
  title: title,
  duration: duration,
  uploader: uploader == null ? null : VideoPerson(kind: VideoPersonKind.user, slug: uploader, name: uploader),
);

({List<BooruPost> items, List<MediaLine<BooruPost>> lines}) arrangePosts(MediaArrangement arrangement, List<BooruPost> posts) =>
    arrangement.arrange(posts, facts: (post) => post.arrangementFacts, id: (post) => post.id);

({List<VideoItem> items, List<MediaLine<VideoItem>> lines}) arrangeVideos(MediaArrangement arrangement, List<VideoItem> videos) =>
    arrangement.arrange(videos, facts: (video) => video.arrangementFacts, id: (video) => video.id);

void main() {
  test('the image viewer steps through Explore as shown, a run\'s images together', () {
    // A at 0, 2, 4 runs (3 in two columns); the strip sits where its first image is.
    final posts = [
      post(1, artists: ['a']), post(2, artists: ['b']), post(3, artists: ['a']),
      post(4, artists: ['c']), post(5, artists: ['a']), post(6, artists: ['d']),
    ];
    expect(BooruPostGridSliver.displayOrder(posts, 2).map((post) => post.postID), [1, 3, 5, 2, 4, 6]);
  });

  // testImagesGroupByArtistAndSeries.
  test('images group by artist and series', () {
    final posts = [
      post(5, artists: ['some_artist'], score: 1),
      post(4, artists: [], copyright: ['show'], score: 9),
      post(3, artists: ['some_artist'], copyright: ['show']),
      post(2, artists: [], score: 5),
      post(1, artists: ['other']),
    ];
    final auto = arrangePosts(const MediaArrangement(), posts);
    expect(
      [
        for (final line in auto.lines) [for (final post in line.items) post.postID],
      ],
      [
        [5, 3],
        [4, 2, 1],
      ],
    );
    expect(auto.lines[0].group?.title, 'some artist');
    // Automatically, images by nobody named stay loose, in the order saved, among the others.
    expect(auto.lines[1].group, isNull);
    expect([for (final post in auto.items) post.postID], [5, 3, 4, 2, 1]);

    // By Artist, they make one Unknown Artist group.
    final byArtist = arrangePosts(const MediaArrangement(grouping: MediaGrouping.artist), posts);
    expect(
      [
        for (final line in byArtist.lines) [for (final post in line.items) post.postID],
      ],
      [
        [5, 3],
        [4, 2],
        [1],
      ],
    );
    expect(byArtist.lines[1].group?.key, FolderArrangement.unknownArtistKey);

    final bySeries = arrangePosts(const MediaArrangement(grouping: MediaGrouping.series), posts);
    expect(
      [
        for (final line in bySeries.lines) [for (final post in line.items) post.postID],
      ],
      [
        [5],
        [4, 3],
        [2, 1],
      ],
    );

    final byScore = arrangePosts(const MediaArrangement(sort: MediaSort.score, grouping: MediaGrouping.none), posts);
    expect([for (final post in byScore.items) post.postID], [4, 2, 5, 3, 1]);
    expect(byScore.lines, isEmpty);

    // An image from a website that does not say who drew it never joins an Explore run.
    expect(post(9, artists: []).runArtists, isNull);
    expect(post(8, artists: [], copyright: ['show']).runArtists, isEmpty);
  });

  // testVideosGroupByUploaderAndStory.
  test('videos group by uploader and story', () {
    final videos = [
      video('e', 'Trip 2', uploader: 'U', duration: 30),
      video('d', 'Solo', duration: 90),
      video('c', 'Trip 1', uploader: 'U', duration: 10),
      video('b', 'Other', uploader: 'V'),
      video('a', 'Lone'),
    ];
    final auto = arrangeVideos(const MediaArrangement(), videos);
    expect(
      [
        for (final line in auto.lines) [for (final video in line.items) video.key],
      ],
      [
        ['e', 'c'],
        // Automatically, videos without an uploader stay loose, where they are.
        ['d', 'b', 'a'],
      ],
    );

    // By Uploader, they make one Unknown Artist group.
    final byUploader = arrangeVideos(const MediaArrangement(grouping: MediaGrouping.artist), videos);
    expect(
      [
        for (final line in byUploader.lines) [for (final video in line.items) video.key],
      ],
      [
        ['e', 'c'],
        ['d', 'a'],
        ['b'],
      ],
    );

    final byStory = arrangeVideos(const MediaArrangement(grouping: MediaGrouping.story), videos);
    final story = byStory.lines.first.group;
    expect(story, isNotNull);
    expect([for (final video in story!.items) video.key], ['c', 'e'], reason: 'a story plays from its first part');

    final longest = arrangeVideos(const MediaArrangement(sort: MediaSort.longest, grouping: MediaGrouping.none), videos);
    expect([for (final video in longest.items) video.key], ['d', 'e', 'c', 'b', 'a']);
    expect([for (final video in const MediaArrangement().members(story.page, videos, facts: (video) => video.arrangementFacts)) video.key], ['c', 'e']);

    // A choice a library does not offer reads as its default.
    expect(const MediaArrangement(sort: MediaSort.score, grouping: MediaGrouping.series).fitted(MediaLibrary.videos), const MediaArrangement());
  });

  test('rows cut loose items and keep groups whole', () {
    final posts = [
      post(5, artists: ['a']),
      post(4, artists: ['b']),
      post(3, artists: ['a']),
      post(2, artists: ['c']),
      post(1, artists: ['d']),
    ];
    final lines = arrangePosts(const MediaArrangement(), posts).lines;
    final rows = MediaRow.rows(lines, 2, id: (post) => post.id);
    expect([for (final row in rows) row.id], ['s:5', 's:4', 's:1']);
    expect(rows[0].group, isNotNull);
    expect([for (final post in rows[1].cards!) post.postID], [4, 2]);
  });

  test("each folder keeps its own choice on the device, in iOS's key and JSON", () {
    final defaults = MemoryPreferences();
    expect(MediaArrangement.stored(defaults, MediaLibrary.images, null), const MediaArrangement());
    const chosen = MediaArrangement(sort: MediaSort.score, grouping: MediaGrouping.series);
    MediaArrangement.store(defaults, chosen, MediaLibrary.images, 'f1');
    expect(defaults.string('images.folder_view.f1'), '{"sort":"score","grouping":"series"}');
    expect(MediaArrangement.stored(defaults, MediaLibrary.images, 'f1'), chosen);
    expect(MediaArrangement.stored(defaults, MediaLibrary.images, null), const MediaArrangement());
    // The default keeps nothing.
    MediaArrangement.store(defaults, const MediaArrangement(), MediaLibrary.images, 'f1');
    expect(defaults.object('images.folder_view.f1'), isNull);
    // Downloads keeps its own.
    MediaArrangement.store(defaults, const MediaArrangement(sort: MediaSort.longest), MediaLibrary.videos, 'downloads');
    expect(MediaArrangement.stored(defaults, MediaLibrary.videos, 'downloads'), const MediaArrangement(sort: MediaSort.longest));
    // Unknown values, and a choice the library does not offer, read as the default.
    defaults.set('videos.folder_view.x', '{"sort":"someday","grouping":"series"}');
    expect(MediaArrangement.stored(defaults, MediaLibrary.videos, 'x'), const MediaArrangement());
    defaults.set('videos.folder_view.y', 'not json');
    expect(MediaArrangement.stored(defaults, MediaLibrary.videos, 'y'), const MediaArrangement());
    defaults.set('images.folder_view.z', '{"sort":"score","grouping":"someday"}');
    expect(MediaArrangement.stored(defaults, MediaLibrary.images, 'z'), const MediaArrangement(sort: MediaSort.score, grouping: MediaGrouping.auto));
    // Auto is the default, listed first; By Artist, chosen, is kept.
    expect(const MediaArrangement().grouping, MediaGrouping.auto);
    expect(MediaLibrary.images.groupings.first, MediaGrouping.auto);
    expect(MediaLibrary.videos.groupings.first, MediaGrouping.auto);
    MediaArrangement.store(defaults, const MediaArrangement(grouping: MediaGrouping.artist), MediaLibrary.images, 'f2');
    expect(defaults.string('images.folder_view.f2'), '{"sort":"saved","grouping":"artist"}');
    expect(MediaArrangement.stored(defaults, MediaLibrary.images, 'f2'), const MediaArrangement(grouping: MediaGrouping.artist));
  });

  test("a group's page holds every item of the group in the folder's order", () {
    final posts = [
      for (var n = 1; n <= 30; n++) post(100 - n, artists: [if (n.isEven) 'a' else 'b$n']),
    ];
    const arrangement = MediaArrangement(sort: MediaSort.savedOldest);
    final layout = arrangePosts(arrangement, posts);
    final group = layout.lines.map((line) => line.group).nonNulls.single;
    expect(group.items, hasLength(15));
    final page = arrangement.members(group.page, posts, facts: (post) => post.arrangementFacts);
    expect([for (final post in page) post.postID], [for (final post in group.items) post.postID]);
  });
}
