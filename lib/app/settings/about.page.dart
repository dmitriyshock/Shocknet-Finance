import 'package:flutter_svg/flutter_svg.dart';
import 'package:monekin/app/shocknight/components.dart';
import 'package:monekin/core/services/shocknight/release_check.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

class AboutPage extends StatefulWidget {
  const AboutPage({super.key});
  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  static const project = ReleaseCheck.project;
  final metadata = PackageInfo.fromPlatform();
  bool checking = false;
  String? note;

  Future<void> open(Uri url) async {
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // A device without a browser can still use the local app.
    }
    if (mounted) inform(context, t.sf.link_error);
  }

  Future<void> check() async {
    if (checking) return;
    setState(() {
      checking = true;
      note = null;
    });
    try {
      final info = await metadata;
      final release = await ReleaseCheck.check(info.version);
      if (!mounted) return;
      if (release == null) {
        note = t.sf.check_none;
        return;
      }
      if (!release.newer) {
        note = t.sf.check_latest;
        return;
      }
      note = t.sf.check_new(version: release.version);
      final yes = await confirmAction(
        context,
        note!,
        t.sf.check_info,
        action: t.sf.check_open,
      );
      if (yes && mounted) await open(release.page);
    } catch (_) {
      note = t.sf.check_error;
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = t.sf;
    Widget link(IconData icon, String name, String url, {String? subtitle}) =>
        SettingRow(
          icon,
          name,
          () => open(Uri.parse(url)),
          detail: subtitle,
          trailing: Icon(
            Icons.open_in_new_rounded,
            color: context.muted,
            size: 17,
          ),
        );
    Widget group(String title, List<Widget> children) => Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(title),
          const SizedBox(height: 8),
          Panel(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(children: children),
          ),
        ],
      ),
    );
    return PageFrame(
      t.more.about_us.display,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(17, 8, 17, 28),
        children: [
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(15),
                      child: ColoredBox(
                        color: Palette.navy,
                        child: SvgPicture.asset(
                          'assets/resources/mark.svg',
                          width: 54,
                          height: 54,
                          excludeFromSemantics: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Shocknet Finance',
                            style: context.heading.copyWith(fontSize: 22),
                          ),
                          FutureBuilder<PackageInfo>(
                            future: metadata,
                            builder: (ctx, snap) {
                              final info = snap.data;
                              return Text(
                                info == null
                                    ? s.about_tagline
                                    : s.about_version(
                                        version: info.version,
                                        code: info.buildNumber,
                                      ),
                                style: ctx.caption,
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(s.about_origin, style: context.caption),
                const SizedBox(height: 18),
                FilledButton.tonalIcon(
                  onPressed: checking ? null : check,
                  icon: checking
                      ? const SizedBox.square(
                          dimension: 17,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.system_update_outlined),
                  label: Text(s.check_version, textAlign: TextAlign.center),
                ),
                const SizedBox(height: 8),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    note ?? s.check_reason,
                    style: context.caption,
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
          ),
          group(s.about_project, [
            link(
              Icons.code_rounded,
              s.about_source,
              project,
              subtitle: ReleaseCheck.repository,
            ),
            link(
              Icons.new_releases_outlined,
              s.about_changes,
              '$project/releases',
            ),
            link(
              Icons.people_outline_rounded,
              s.about_credits,
              'https://github.com/enrique-lozano/Monekin/graphs/contributors',
            ),
            link(
              Icons.bug_report_outlined,
              s.about_issue,
              '$project/issues',
              subtitle: s.about_issue_detail,
            ),
          ]),
          group(s.about_legal, [
            link(
              Icons.gavel_outlined,
              'GNU AGPL 3.0',
              '$project/blob/main/LICENSE',
            ),
            link(
              Icons.privacy_tip_outlined,
              s.about_privacy,
              '$project/blob/main/docs/PRIVACY_POLICY.md',
            ),
            SettingRow(
              Icons.library_books_outlined,
              s.about_licenses,
              () async {
                final info = await metadata;
                if (context.mounted) {
                  showLicensePage(
                    context: context,
                    applicationName: 'Shocknet Finance',
                    applicationVersion: info.version,
                    applicationLegalese: s.about_origin,
                  );
                }
              },
            ),
          ]),
        ],
      ),
    );
  }
}
