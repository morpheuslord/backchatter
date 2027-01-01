import {notFound} from 'next/navigation';
import {Screen, type Name} from '@/screens';

const NAMES = ['overview', 'live', 'findings', 'collections', 'analysis', 'history', 'traffic', 'apps', 'timeline', 'wifi', 'bluetooth', 'towers', 'satellites', 'radio', 'nfc', 'cleaning', 'devices', 'access'];

export default async function Page({params}: {params: Promise<{screen: string}>}) {
  const {screen} = await params;
  if (!NAMES.includes(screen)) notFound();
  return <Screen name={screen as Name} />;
}
