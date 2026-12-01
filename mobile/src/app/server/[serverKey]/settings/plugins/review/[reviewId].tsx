// A package's install or update review (phone P6, Task 3); the page sets
// its own title (`Install <name>` or `Update <name>`).
import { useLocalSearchParams } from 'expo-router';

import { ReviewSheet } from '@/features/pluginsAdmin/ReviewSheet';

export default function PluginReviewRoute() {
  const { serverKey, reviewId } = useLocalSearchParams<{ serverKey: string; reviewId: string }>();
  return <ReviewSheet serverKey={serverKey ?? ''} reviewId={reviewId ?? ''} />;
}
