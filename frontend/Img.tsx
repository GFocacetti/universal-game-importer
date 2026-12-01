// An image that shows it is loading: a softly pulsing placeholder in its place until the picture
// arrives, then the picture fades in. Every picture in UGI goes through here.
import React, { useLayoutEffect, useRef, useState } from 'react';

type Props = React.ImgHTMLAttributes<HTMLImageElement>;

export function Img({ className, onLoad, onError, ...props }: Props) {
	const ref = useRef<HTMLImageElement>(null);
	// 'wait': not here yet; 'cached': already there when shown (no fade); 'in': just arrived
	const [phase, setPhase] = useState<'wait' | 'cached' | 'in'>('wait');
	useLayoutEffect(() => {
		const img = ref.current;
		setPhase(img?.complete && img.naturalWidth ? 'cached' : 'wait');
	}, [props.src]);
	const extra = phase === 'wait' ? 'ugi-img-wait' : phase === 'in' ? 'ugi-img-in' : '';
	return (
		<img
			ref={ref}
			alt=""
			{...props}
			className={[className, extra].filter(Boolean).join(' ') || undefined}
			onLoad={(e) => {
				setPhase((p) => (p === 'wait' ? 'in' : p));
				onLoad?.(e);
			}}
			onError={(e) => {
				// No picture: the placeholder goes, whatever replaces it is up to the caller
				setPhase('cached');
				onError?.(e);
			}}
		/>
	);
}
