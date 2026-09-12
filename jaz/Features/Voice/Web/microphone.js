export async function requestMicrophone() {
  if (!navigator.mediaDevices?.getUserMedia) {
    throw new Error('Live microphone capture is unavailable on this device.')
  }
  try {
    return await navigator.mediaDevices.getUserMedia({
      audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
    })
  } catch (error) {
    if (error.name === 'NotAllowedError') {
      throw new Error('Allow Jaz to use the microphone in iPhone Settings, then try again.')
    }
    throw error
  }
}
