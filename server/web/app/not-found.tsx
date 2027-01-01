import Link from 'next/link';

export default function NotFound() { return <div className="empty"><h2>There is no page here</h2><p>The address is wrong or old.</p><Link className="btn" href="/overview">Go to Overview</Link></div>; }
