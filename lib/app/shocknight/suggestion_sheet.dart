import 'package:monekin/core/database/services/shocknight/ai_categorizer.dart';
import 'package:monekin/core/services/shocknight/model_request.dart';

import 'ai_settings.dart' show aiLabel, aiReason;
import 'cloud_ui.dart';
import 'components.dart';

Future<FinanceDraft?> suggestCategories(
  BuildContext context,
  AppDB db,
  FinanceDraft draft,
) async {
  final ai = AiAccess.device;
  final request = ModelRequest(ai);
  try {
    final proposal = await CategoryProposal.prepare(db, draft);
    if (!context.mounted) return null;
    if (proposal.candidates.isEmpty || proposal.categories.isEmpty) {
      inform(context, t.sf.item_known);
      return null;
    }
    final selection = await ai.selected();
    if (!context.mounted) return null;
    if (selection.provider == AiProvider.local) {
      inform(context, t.sf.item_no_model);
      return null;
    }
    final agreed = await sheet<bool>(
      context,
      (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(19, 0, 19, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t.sf.item_ai_heading, style: ctx.heading),
            Text(
              '${aiLabel(selection.provider)} · ${selection.model}',
              style: ctx.caption,
            ),
            const SizedBox(height: 10),
            Text(t.sf.item_ai_info),
            const SizedBox(height: 14),
            for (final row in proposal.candidates) Text('• ${row.label}'),
            ExpansionTile(
              title: Text(t.sf.categories),
              tilePadding: EdgeInsets.zero,
              children: [
                Text((proposal.payload['categories'] as List).join(' · ')),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(t.sf.item_suggest),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t.sf.cancel),
            ),
          ],
        ),
      ),
    );
    if (agreed != true || !context.mounted) return null;
    return await whileBusy(
      context,
      t.sf.composing,
      () => proposal.suggest(selection, request),
    );
  } catch (error) {
    if (context.mounted) inform(context, aiReason(error));
    return null;
  } finally {
    request.close();
  }
}
