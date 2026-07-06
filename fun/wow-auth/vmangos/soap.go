package vmangos

import (
	"encoding/xml"
	"fmt"
	"io/ioutil"
	"net/http"
	"strings"
)

// SoapClient represents a VMangos SOAP API client
type SoapClient struct {
	Username string
	Password string
	BaseURL  string
}

// NewSoapClient prepares a SOAP client (does not connect immediately)
func NewSoapClient(username, password, host string, port int) SoapClient {
	baseURL := fmt.Sprintf("http://%s:%d/", host, port)
	return SoapClient{
		Username: username,
		Password: password,
		BaseURL:  baseURL,
	}
}

// SoapResponse represents the structure of the SOAP response
type SoapResponse struct {
	XMLName xml.Name `xml:"Envelope"`
	Body    struct {
		XMLName         xml.Name `xml:"Body"`
		CommandResponse struct {
			XMLName xml.Name `xml:"executeCommandResponse"`
			Result  string   `xml:"result"`
		}
	}
}

// AccountExists checks if an account exists
func (c *SoapClient) AccountExists(username string) (bool, error) {
	command := fmt.Sprintf("account characters %s", username)
	response, err := c.executeCommand(command)
	if err != nil {
		if strings.Contains(err.Error(), "500 Internal Server Error") {
			return false, nil
		}

		return false, err
	}

	if strings.Contains(strings.ToLower(response), "account not exist") {
		return false, nil
	}

	return true, nil
}

// CreateAccount creates a new account
func (c *SoapClient) CreateAccount(username, password string) error {
	command := fmt.Sprintf("account create %s %s", username, password)
	response, err := c.executeCommand(command)
	if err != nil {
		return err
	}

	expectedResponse := fmt.Sprintf("Account created: %s", username)
	if !strings.Contains(response, expectedResponse) {
		return fmt.Errorf("unexpected response: %s", response)
	}

	return nil
}

// ChangePassword changes the password for an account
func (c *SoapClient) ChangePassword(username, password string) error {
	command := fmt.Sprintf("account set password %s %s %s", username, password, password)
	response, err := c.executeCommand(command)
	if err != nil {
		return err
	}

	if !strings.Contains(response, "The password was changed") {
		return fmt.Errorf("unexpected response: %s", response)
	}

	return nil
}

// executeCommand sends a SOAP request to execute a command on the server
func (c *SoapClient) executeCommand(command string) (string, error) {
	// Construct SOAP envelope
	var sb strings.Builder
	xml.EscapeText(&sb, []byte(command))
	escapedCommand := sb.String()

	soapEnvelope := `<?xml version="1.0" encoding="utf-8"?>
<soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/"
               xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
               xmlns:xsd="http://www.w3.org/2001/XMLSchema">
  <soap:Body>
    <executeCommand xmlns="urn:MaNGOS">
      <command>` + escapedCommand + `</command>
    </executeCommand>
  </soap:Body>
</soap:Envelope>`

	// Create HTTP request
	req, err := http.NewRequest("POST", c.BaseURL, strings.NewReader(soapEnvelope))
	if err != nil {
		return "", fmt.Errorf("failed to create request: %w", err)
	}

	// Set headers
	req.Header.Set("Content-Type", "text/xml; charset=utf-8")
	req.Header.Set("SOAPAction", "\"urn:MaNGOS#executeCommand\"")
	req.SetBasicAuth(c.Username, c.Password)

	// Execute request
	client := &http.Client{}
	resp, err := client.Do(req)
	if err != nil {
		return "", fmt.Errorf("failed to execute request: %w", err)
	}
	defer resp.Body.Close()

	// Check status code
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("SOAP request failed with status: %s", resp.Status)
	}

	// Read response body
	body, err := ioutil.ReadAll(resp.Body)
	if err != nil {
		return "", fmt.Errorf("failed to read response: %w", err)
	}

	// Parse the SOAP response
	var soapResponse SoapResponse
	err = xml.Unmarshal(body, &soapResponse)
	if err != nil {
		// Fallback to string matching if XML parsing fails
		resultStart := strings.Index(string(body), "<result>")
		resultEnd := strings.Index(string(body), "</result>")

		if resultStart != -1 && resultEnd != -1 {
			return string(body[resultStart+8 : resultEnd]), nil
		}

		return "", fmt.Errorf("failed to parse SOAP response: %w\nResponse: %s", err, body)
	}

	// Return the result (which may be empty for success cases)
	return soapResponse.Body.CommandResponse.Result, nil
}
